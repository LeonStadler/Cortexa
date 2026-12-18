import ASRCore
import DictationOrchestrationCore
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationLiveInsertionLifecycleCoordinatorTests: XCTestCase {
    func testGenerationAdvancesMonotonicallyAndSynchronouslyInvalidatesTranscriptUpdates() throws {
        let sessionLock = NSLock()
        let transcriptUpdates = LiveTranscriptUpdateCoordinator()
        let lifecycle = makeLifecycle(sessionLock: sessionLock, transcriptUpdates: transcriptUpdates)
        sessionLock.lock()
        defer { sessionLock.unlock() }
        lifecycle.configureTranscriptUpdates(
            stabilizer: StreamingCommitStabilizer(stabilityThreshold: 1))

        let initialGeneration = lifecycle.currentGeneration
        let initialRequest = try XCTUnwrap(makeRequest(
            transcriptUpdates: transcriptUpdates,
            generation: initialGeneration,
            text: "erste Fassung"))
        XCTAssertEqual(transcriptUpdates.currentVersion?.generation, initialGeneration)

        let firstInvalidation = lifecycle.invalidateTranscriptUpdates()

        XCTAssertEqual(firstInvalidation, initialGeneration + 1)
        XCTAssertNil(transcriptUpdates.currentVersion)
        XCTAssertNil(makeRequest(
            transcriptUpdates: transcriptUpdates,
            generation: initialGeneration,
            text: initialRequest.text))

        let secondInvalidation = lifecycle.invalidateTranscriptUpdates()
        XCTAssertEqual(secondInvalidation, firstInvalidation + 1)
        XCTAssertEqual(lifecycle.currentGeneration, secondInvalidation)
    }

    func testWaitingTargetAdmissionRequiresTheCurrentStreamingSession() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let delivery = LiveTextDeliveryCoordinator(
            insertionService: StreamingTextInsertionService())
        let lifecycle = makeLifecycle(
            sessionLock: sessionLock,
            sessionState: sessionState,
            delivery: delivery,
            transcriptUpdates: LiveTranscriptUpdateCoordinator())
        let sessionID = UUID()

        XCTAssertTrue(lifecycle.isGenerationCurrent(0))

        XCTAssertEqual(
            sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(sessionState.handle(.recordingStarted(sessionID: sessionID)), .applied)
        delivery.begin(target: nil)

        XCTAssertEqual(lifecycle.currentWaitingStreamingSessionID(), sessionID)
        XCTAssertTrue(lifecycle.isWaitingStreamingSessionCurrent(sessionID))
        XCTAssertFalse(lifecycle.isWaitingStreamingSessionCurrent(UUID()))

        delivery.setWaitingForTarget(false)
        XCTAssertNil(lifecycle.currentWaitingStreamingSessionID())
        XCTAssertFalse(lifecycle.isWaitingStreamingSessionCurrent(sessionID))

        XCTAssertTrue(sessionState.reset(sessionID: sessionID))
        XCTAssertEqual(
            sessionState.handle(.startRequested(sessionID: UUID(), mode: .finalizeInsert)),
            .applied)
        delivery.begin(target: nil)
        XCTAssertNil(lifecycle.currentWaitingStreamingSessionID())
        XCTAssertTrue(lifecycle.isGenerationCurrent(0))
    }

    func testResetTranscriptStabilizerWaitsForSessionLock() {
        let sessionLock = NSLock()
        let lifecycle = makeLifecycle(sessionLock: sessionLock)
        let operationStarted = DispatchSemaphore(value: 0)
        let operationCompleted = DispatchSemaphore(value: 0)

        sessionLock.lock()
        DispatchQueue.global().async {
            operationStarted.signal()
            lifecycle.resetTranscriptStabilizer()
            operationCompleted.signal()
        }

        XCTAssertEqual(operationStarted.wait(timeout: .now() + 5), .success)
        let wasBlockedBySessionLock = operationCompleted.wait(timeout: .now()) == .timedOut
        sessionLock.unlock()

        XCTAssertTrue(wasBlockedBySessionLock)
        XCTAssertEqual(operationCompleted.wait(timeout: .now() + 5), .success)
    }

    func testCancellationInvalidatesBeforeInsertionQueueBarrier() async {
        let state = makeLockedState()
        let insertionCoordinator = makeIdleInsertionCoordinator()
        let taskHolder = LiveInsertionLifecycleTaskHolder()
        let lifecycle = state.coordinator
        let coordinator = DictationSessionLifecycleCoordinator(
            operations: DictationSessionLifecycleOperations(
                cleanupIsActive: { false },
                waitForCleanup: {},
                stopActiveSession: { _ in },
                startSession: { _ in },
                publishStatus: { _, _ in },
                publishDebug: { _ in },
                waitForJournalFinish: {},
                admitCancellation: { _ in true },
                waitForDurableJobStart: { _ in false },
                sessionIsCurrent: { _ in true },
                invalidateLiveInsertion: {
                    let generation = state.invalidate(eventPrefix: "cancel-invalidate-")
                    state.record("actor-handoff-" + String(generation))
                    taskHolder.set(lifecycle.notifyInsertionCoordinatorAfterUnlock(
                        insertionCoordinator,
                        invalidatedBefore: generation))
                },
                waitForInsertion: {
                    state.record("insertion-barrier-" + String(state.currentGeneration()))
                },
                cancelSpeech: { _ in },
                markInterrupted: { _ in },
                stopAudioAndDrain: {},
                waitForCaptureStartCompletion: { _ in },
                flushAudioJournal: {},
                cleanupSession: { _ in false },
                finishJournal: { _ in },
                publishDiagnostic: { _ in }), commandState: DictationSessionOwner())

        let didCancel = await coordinator.cancel(sessionID: UUID())
        if let notification = taskHolder.task() {
            await notification.value
        }

        XCTAssertTrue(didCancel)
        XCTAssertEqual(state.events(), [
            "cancel-invalidate-1",
            "actor-handoff-1",
            "insertion-barrier-1"
        ])
    }

    func testCleanupResetsAndInvalidatesUnderSessionLockBeforeActorNotification() async {
        let state = makeLockedState()
        let insertionCoordinator = makeIdleInsertionCoordinator()
        let taskHolder = LiveInsertionLifecycleTaskHolder()
        let lifecycle = state.coordinator
        let cleanup = DictationSessionCleanupCoordinator(
            operations: DictationSessionCleanupOperations(
                claimCleanup: { _ in true },
                publishDebug: { _ in },
                stopAudioCapture: {},
                waitForProcessingQueue: {},
                registerJournalFinish: { _ in },
                resetSessionState: { _ in state.resetAndInvalidate() },
                endAIProcessingSession: { _ in },
                resetLiveAIResilience: {},
                cancelStartTask: { _ in },
                cancelPendingStreamingInsertion: {},
                invalidateLiveInsertion: { generation in
                    let sessionLockWasReleased = state.canAcquireSessionLock()
                    state.record(
                        "actor-handoff-" + String(generation) + "-unlocked-" + String(sessionLockWasReleased))
                    taskHolder.set(lifecycle.notifyInsertionCoordinatorAfterUnlock(
                        insertionCoordinator,
                        invalidatedBefore: generation))
                },
                cancelStreamingAndWait: { _ in },
                resumePausedPlayback: {},
                resetTranscriptStabilizer: {},
                publishSessionActivity: { _ in },
                scheduleRuntimeUnload: {},
                releaseCleanup: { _ in },
                publishDiagnostic: { _ in }))

        let didCleanup = await cleanup.cleanup(sessionID: UUID())
        if let notification = taskHolder.task() {
            await notification.value
        }

        XCTAssertTrue(didCleanup)
        XCTAssertEqual(state.events(), [
            "session-reset",
            "transcript-invalidate-1",
            "actor-handoff-1-unlocked-true"
        ])
    }

    func testActorNotificationHandoffCancelsOldGenerationAndAllowsNewGeneration() async {
        let sessionLock = NSLock()
        let lifecycle = makeLifecycle(sessionLock: sessionLock)
        let oldProcessingStarted = LiveInsertionLifecycleLatch()
        let oldProcessingCancelled = LiveInsertionLifecycleLatch()
        let delivered = LiveInsertionLifecycleResults()
        let insertionCoordinator = LiveInsertionCoordinator(
            process: { request in
                if request.generation == 0 {
                    await oldProcessingStarted.open()
                    do {
                        try await Task.sleep(for: .seconds(30))
                    } catch {
                        await oldProcessingCancelled.open()
                    }
                }
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: request.text)
            },
            deliver: { result in await delivered.append(result) })

        await insertionCoordinator.submit(LiveInsertionRequest(
            generation: 0,
            sequence: 1,
            text: "alte Session"))
        await oldProcessingStarted.wait()

        let newGeneration = sessionLock.withLock {
            lifecycle.invalidateTranscriptUpdates()
        }
        let notification = lifecycle.notifyInsertionCoordinatorAfterUnlock(
            insertionCoordinator,
            invalidatedBefore: newGeneration)
        await notification.value
        await oldProcessingCancelled.wait()

        await insertionCoordinator.submit(LiveInsertionRequest(
            generation: 0,
            sequence: 2,
            text: "verspätete alte Session"))
        await insertionCoordinator.submit(LiveInsertionRequest(
            generation: newGeneration,
            sequence: 1,
            text: "neue Session"))
        await insertionCoordinator.waitUntilIdle(generation: newGeneration)

        let results = await delivered.snapshot()
        XCTAssertEqual(results.map(\.generation), [newGeneration])
        XCTAssertEqual(results.map(\.text), ["neue Session"])
    }

    private func makeRequest(
        transcriptUpdates: LiveTranscriptUpdateCoordinator,
        generation: UInt64,
        text: String
    ) -> LiveInsertionRequest? {
        transcriptUpdates.makeRequest(
            from: PartialTranscript(text: text, sequenceNumber: 1),
            generation: generation,
            locale: Locale(identifier: "de_DE"),
            applySnippets: { text, _ in text },
            applyStableCommit: { _ in true })
    }

    private func makeIdleInsertionCoordinator() -> LiveInsertionCoordinator {
        LiveInsertionCoordinator(
            process: { request in
                LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: request.text)
            },
            deliver: { _ in })
    }

    private func makeLifecycle(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        delivery: LiveTextDeliveryCoordinator,
        transcriptUpdates: LiveTranscriptUpdateCoordinator
    ) -> DictationLiveInsertionLifecycleCoordinator {
        DictationLiveInsertionLifecycleCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            liveTextDeliveryCoordinator: delivery,
            transcriptUpdates: transcriptUpdates)
    }

    private func makeLifecycle(
        sessionLock: NSLock,
        transcriptUpdates: LiveTranscriptUpdateCoordinator
    ) -> DictationLiveInsertionLifecycleCoordinator {
        makeLifecycle(
            sessionLock: sessionLock,
            sessionState: DictationSessionOwner(),
            delivery: LiveTextDeliveryCoordinator(
                insertionService: StreamingTextInsertionService()),
            transcriptUpdates: transcriptUpdates)
    }

    private func makeLifecycle(sessionLock: NSLock) -> DictationLiveInsertionLifecycleCoordinator {
        makeLifecycle(
            sessionLock: sessionLock,
            transcriptUpdates: LiveTranscriptUpdateCoordinator())
    }

    private func makeLockedState() -> LockedLiveInsertionLifecycleState {
        let sessionLock = NSLock()
        return LockedLiveInsertionLifecycleState(
            coordinator: makeLifecycle(sessionLock: sessionLock),
            sessionLock: sessionLock)
    }
}

private final class LockedLiveInsertionLifecycleState: @unchecked Sendable {
    let coordinator: DictationLiveInsertionLifecycleCoordinator
    private let sessionLock: NSLock
    private let lock = NSLock()
    private var recordedEvents: [String] = []

    init(coordinator: DictationLiveInsertionLifecycleCoordinator, sessionLock: NSLock) {
        self.coordinator = coordinator
        self.sessionLock = sessionLock
    }

    func invalidate(eventPrefix: String) -> UInt64 {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let generation = coordinator.invalidateTranscriptUpdates()
        record("\(eventPrefix)\(generation)")
        return generation
    }

    func resetAndInvalidate() -> UInt64 {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        record("session-reset")
        let generation = coordinator.invalidateTranscriptUpdates()
        record("transcript-invalidate-\(generation)")
        return generation
    }

    func currentGeneration() -> UInt64 {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return coordinator.currentGeneration
    }

    func canAcquireSessionLock() -> Bool {
        guard sessionLock.try() else { return false }
        sessionLock.unlock()
        return true
    }

    func record(_ event: String) {
        lock.lock()
        defer { lock.unlock() }
        recordedEvents.append(event)
    }

    func events() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedEvents
    }
}

private final class LiveInsertionLifecycleTaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedTask: Task<Void, Never>?

    func set(_ task: Task<Void, Never>) {
        lock.lock()
        defer { lock.unlock() }
        storedTask = task
    }

    func task() -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return storedTask
    }
}

private actor LiveInsertionLifecycleLatch {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor LiveInsertionLifecycleResults {
    private var results: [LiveInsertionResult] = []

    func append(_ result: LiveInsertionResult) {
        results.append(result)
    }

    func snapshot() -> [LiveInsertionResult] {
        results
    }
}
