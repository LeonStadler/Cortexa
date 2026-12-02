import ASRCore
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationLiveTranscriptCoordinatorTests: XCTestCase {
    func testAcceptedPartialCommitsStablePrefixAndSubmitsInsertionRequest() async throws {
        let sessionID = UUID()
        let sessionState = makeRecordingSession(sessionID: sessionID)
        let updates = LiveTranscriptUpdateCoordinator()
        updates.configure(
            generation: 1,
            stabilizer: StreamingCommitStabilizer(
                stabilityThreshold: 1,
                rewriteScope: .currentSentence))
        let insertionQueue = DispatchQueue(label: "dictation.live-transcript.accepted-test")
        let generation = LockedLiveTranscriptGeneration(value: 1)
        let trace = DictationLiveTranscriptTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            updates: updates,
            insertionQueue: insertionQueue,
            generation: generation,
            trace: trace)

        coordinator.handlePartial(
            PartialTranscript(text: "Hallo. offener tail", sequenceNumber: 8),
            sessionID: sessionID)
        await waitForQueuedWork(on: insertionQueue, coordinator: coordinator)

        XCTAssertEqual(trace.requestBuildCount, 1)
        XCTAssertEqual(trace.commits.map(\.committedPrefix), ["Hallo. "])
        XCTAssertEqual(sessionState.snapshot().committedText, "Hallo. ")
        XCTAssertEqual(trace.requests, [LiveInsertionRequest(
            generation: 1,
            sequence: 8,
            text: "Guten Tag. offener tail")])
    }

    func testInvalidatedGenerationDropsPartialWaitingInInsertionQueue() async {
        let sessionID = UUID()
        let sessionState = makeRecordingSession(sessionID: sessionID)
        let updates = LiveTranscriptUpdateCoordinator()
        updates.configure(generation: 1, stabilizer: StreamingCommitStabilizer())
        let insertionQueue = DispatchQueue(label: "dictation.live-transcript.stale-test")
        let queueEntered = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        insertionQueue.async {
            queueEntered.signal()
            _ = releaseQueue.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(queueEntered.wait(timeout: .now() + 5), .success)

        let generation = LockedLiveTranscriptGeneration(value: 1)
        let trace = DictationLiveTranscriptTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            updates: updates,
            insertionQueue: insertionQueue,
            generation: generation,
            trace: trace)
        coordinator.handlePartial(
            PartialTranscript(text: "altes Partial", sequenceNumber: 3),
            sessionID: sessionID)

        generation.set(2)
        updates.invalidate(to: 2)
        releaseQueue.signal()
        await waitForQueuedWork(on: insertionQueue, coordinator: coordinator)

        XCTAssertEqual(trace.requestBuildCount, 0)
        XCTAssertTrue(trace.commits.isEmpty)
        XCTAssertTrue(trace.requests.isEmpty)
        XCTAssertTrue(sessionState.snapshot().committedText.isEmpty)
    }

    private func makeCoordinator(
        sessionState: SynchronizedSessionState,
        updates: LiveTranscriptUpdateCoordinator,
        insertionQueue: DispatchQueue,
        generation: LockedLiveTranscriptGeneration,
        trace: DictationLiveTranscriptTestTrace
    ) -> DictationLiveTranscriptCoordinator {
        DictationLiveTranscriptCoordinator(
            sessionLock: NSLock(),
            sessionState: sessionState,
            insertionQueue: insertionQueue,
            transcriptUpdates: updates,
            operations: DictationLiveTranscriptOperations(
                speechActivityDetected: { false },
                hasLockedTarget: { true },
                currentGeneration: { generation.value },
                makeRequest: { transcriptUpdates, partial, sessionID, requestedGeneration in
                    trace.recordRequestBuild()
                    return transcriptUpdates.makeRequest(
                        from: partial,
                        generation: requestedGeneration,
                        locale: Locale(identifier: "de_DE"),
                        applySnippets: { text, _ in
                            text.replacingOccurrences(of: "Hallo", with: "Guten Tag")
                        },
                        applyStableCommit: { stable in
                            trace.recordCommit(stable)
                            return sessionState.handle(
                                .stableCommit(
                                    sessionID: sessionID,
                                    committedPrefix: stable.committedPrefix,
                                    tail: stable.tail)) == .applied
                        })
                },
                submitRequest: { request in trace.recordRequest(request) }))
    }

    private func makeRecordingSession(sessionID: UUID) -> SynchronizedSessionState {
        let state = SynchronizedSessionState()
        _ = state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        _ = state.handle(.recordingStarted(sessionID: sessionID))
        _ = state.handle(.audioChunk(sessionID: sessionID))
        return state
    }

    private func waitForQueuedWork(
        on queue: DispatchQueue,
        coordinator: DictationLiveTranscriptCoordinator
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
        await coordinator.currentSubmissionTask()?.value
    }
}

private final class LockedLiveTranscriptGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: UInt64

    init(value: UInt64) {
        storedValue = value
    }

    var value: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: UInt64) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}

private final class DictationLiveTranscriptTestTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequestBuildCount = 0
    private var storedCommits: [StableCommitResult] = []
    private var storedRequests: [LiveInsertionRequest] = []

    var requestBuildCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedRequestBuildCount
    }

    var commits: [StableCommitResult] {
        lock.lock()
        defer { lock.unlock() }
        return storedCommits
    }

    var requests: [LiveInsertionRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    func recordRequestBuild() {
        lock.lock()
        storedRequestBuildCount += 1
        lock.unlock()
    }

    func recordCommit(_ result: StableCommitResult) {
        lock.lock()
        storedCommits.append(result)
        lock.unlock()
    }

    func recordRequest(_ request: LiveInsertionRequest) {
        lock.lock()
        storedRequests.append(request)
        lock.unlock()
    }
}
