#if canImport(XCTest)
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationSessionAbortCoordinatorTests: XCTestCase {
    func testReservedAbortWinsOverConcurrentStopAdmission() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        let insertionStarted = AsyncStream<Void>.makeStream()
        let insertionRelease = AsyncStream<Void>.makeStream()
        var insertionStartedIterator = insertionStarted.stream.makeAsyncIterator()
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: {
                insertionStarted.continuation.yield(())
                for await _ in insertionRelease.stream { break }
            },
            ownsSessionAfterInsertion: true,
            persistenceFailure: nil,
            trace: trace)

        let abortTask = Task {
            await coordinator.abort(reason: "concurrent ASR failure", requiredActiveSession: sessionID)
        }
        _ = await insertionStartedIterator.next()

        XCTAssertEqual(sessionState.requestStop(sessionID: sessionID), .ignoredInvalidTransition)
        XCTAssertEqual(sessionState.snapshot().state, .recording)
        XCTAssertTrue(sessionState.hasAbortAdmission)

        insertionRelease.continuation.yield(())
        await abortTask.value

        XCTAssertEqual(sessionState.snapshot().state, .idle)
        XCTAssertFalse(sessionState.hasAbortAdmission)
        XCTAssertEqual(trace.events.filter { $0 == "cleanup" }.count, 1)
        XCTAssertEqual(trace.events.filter { $0 == "finish-journal" }.count, 1)
        XCTAssertFalse(trace.events.contains("persist-final-result"))
    }

    func testStopFailureMayAbortItsOwnRecoverableErrorSession() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        XCTAssertEqual(sessionState.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(sessionState.snapshot().state, .finalizing)
        XCTAssertEqual(
            sessionState.handle(.sessionFailed(sessionID: sessionID, reason: "finalize failed")),
            .applied)
        XCTAssertEqual(
            sessionState.snapshot().state,
            .error(recoverable: true, message: "finalize failed"))
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: { trace.append("wait-insertion") },
            ownsSessionAfterInsertion: true,
            persistenceFailure: nil,
            trace: trace)

        await coordinator.abortAfterStopFailure(reason: "finalize failed", sessionID: sessionID)

        XCTAssertTrue(trace.events.contains("persist-failed"))
        XCTAssertEqual(trace.events.filter { $0 == "cleanup" }.count, 1)
        XCTAssertEqual(trace.events.filter { $0 == "finish-journal" }.count, 1)
        XCTAssertFalse(sessionState.hasAbortAdmission)
    }

    func testLateASRFailureCannotAbortAfterStopEnteredDelivery() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        XCTAssertEqual(sessionState.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(
            sessionState.handle(.finalSegment(sessionID: sessionID, text: "final text")),
            .applied)
        XCTAssertEqual(sessionState.snapshot().state, .inserting)
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: { trace.append("wait-insertion") },
            ownsSessionAfterInsertion: true,
            persistenceFailure: nil,
            trace: trace)

        await coordinator.abort(reason: "late ASR failure", requiredActiveSession: sessionID)

        XCTAssertFalse(sessionState.hasAbortAdmission)
        XCTAssertTrue(trace.events.isEmpty)
        XCTAssertEqual(sessionState.snapshot().state, .inserting)
    }

    func testAdmissionStaysReservedUntilJournalFinishAndRejectsDuplicateAbort() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        let insertionStarted = AsyncStream<Void>.makeStream()
        let insertionRelease = AsyncStream<Void>.makeStream()
        var insertionStartedIterator = insertionStarted.stream.makeAsyncIterator()
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: {
                trace.append("wait-insertion")
                insertionStarted.continuation.yield(())
                for await _ in insertionRelease.stream { break }
            },
            ownsSessionAfterInsertion: true,
            persistenceFailure: nil,
            trace: trace)

        let abortTask = Task {
            await coordinator.abort(reason: "test failure", requiredActiveSession: nil)
        }
        _ = await insertionStartedIterator.next()
        XCTAssertTrue(sessionState.hasAbortAdmission)

        await coordinator.abort(reason: "duplicate failure", requiredActiveSession: nil)

        XCTAssertTrue(sessionState.hasAbortAdmission)
        XCTAssertEqual(trace.admissionCount, 1)
        XCTAssertEqual(trace.events, ["admitted", "invalidate", "wait-insertion"])

        insertionRelease.continuation.yield(())
        await abortTask.value

        XCTAssertFalse(sessionState.hasAbortAdmission)
        XCTAssertEqual(trace.events, [
            "admitted",
            "invalidate",
            "wait-insertion",
            "ownership-check",
            "sound-settings",
            "mark-failed",
            "persist-failed",
            "cancel-speech",
            "error-status",
            "cleanup",
            "finish-journal",
            "diagnostic:test failure",
            "failure-sound",
            "admission-released"
        ])
    }

    func testLostSessionOwnershipReleasesAbortAdmissionWithoutCleanup() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: { trace.append("wait-insertion") },
            ownsSessionAfterInsertion: false,
            persistenceFailure: nil,
            trace: trace)

        await coordinator.abort(reason: "stale failure", requiredActiveSession: nil)

        XCTAssertFalse(sessionState.hasAbortAdmission)
        XCTAssertEqual(trace.events, [
            "admitted",
            "invalidate",
            "wait-insertion",
            "ownership-check",
            "admission-released"
        ])
    }

    func testLateFailureFromDifferentSessionIsIgnored() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: { trace.append("wait-insertion") },
            ownsSessionAfterInsertion: true,
            persistenceFailure: nil,
            trace: trace)

        await coordinator.abort(reason: "late failure", requiredActiveSession: UUID())

        XCTAssertFalse(sessionState.hasAbortAdmission)
        XCTAssertTrue(trace.events.isEmpty)
    }

    func testPersistenceFailureStillCancelsAndFinishesJournal() async throws {
        let sessionState = makeRecordingSession()
        let sessionID = try XCTUnwrap(sessionState.snapshot().sessionID)
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            waitForInsertion: { trace.append("wait-insertion") },
            ownsSessionAfterInsertion: true,
            persistenceFailure: .failed,
            trace: trace)

        await coordinator.abort(reason: "persist failure case", requiredActiveSession: nil)

        XCTAssertTrue(trace.events.contains("diagnostic:persist-failed-error"))
        XCTAssertTrue(trace.events.contains("cancel-speech"))
        XCTAssertTrue(trace.events.contains("cleanup"))
        XCTAssertTrue(trace.events.contains("finish-journal"))
        XCTAssertFalse(sessionState.hasAbortAdmission)
    }

    private func makeCoordinator(
        sessionState: SynchronizedSessionState,
        sessionID: UUID,
        waitForInsertion: @escaping @Sendable () async -> Void,
        ownsSessionAfterInsertion: Bool,
        persistenceFailure: AbortTestPersistenceFailure?,
        trace: AbortLifecycleTestTrace
    ) -> DictationSessionAbortCoordinator {
        DictationSessionAbortCoordinator(operations: DictationSessionAbortOperations(
            admitAbort: { requiredSessionID, condition in
                if let requiredSessionID, requiredSessionID != sessionID { return nil }
                guard let admission = sessionState.reserveAbort(
                    sessionID: sessionID,
                    condition: condition) else { return nil }
                trace.recordAdmission()
                return admission
            },
            abortStillOwnsSession: { admission in
                trace.append("ownership-check")
                return ownsSessionAfterInsertion && sessionState.abortAdmissionIsCurrent(admission)
            },
            clearAbortAdmission: { admission in
                _ = sessionState.releaseAbortAdmission(admission)
                trace.append("admission-released")
            },
            invalidateLiveInsertion: { trace.append("invalidate") },
            waitForInsertion: waitForInsertion,
            currentSoundFeedback: {
                trace.append("sound-settings")
                return nil
            },
            markFailed: { requestedSessionID, reason in
                guard requestedSessionID == sessionID else { return }
                trace.append("mark-failed")
                _ = sessionState.handle(.sessionFailed(sessionID: sessionID, reason: reason))
            },
            persistFailed: { _, _ in
                if let persistenceFailure { throw persistenceFailure }
                trace.append("persist-failed")
            },
            cancelSpeech: { _ in trace.append("cancel-speech") },
            publishErrorStatus: { _ in trace.append("error-status") },
            cleanupSession: { requestedSessionID in
                guard requestedSessionID == sessionID else { return false }
                trace.append("cleanup")
                sessionState.reset()
                return true
            },
            finishJournal: { _ in trace.append("finish-journal") },
            publishDiagnostic: { message in
                if message.hasPrefix("Fehlerstatus konnte nicht gespeichert werden:") {
                    trace.append("diagnostic:persist-failed-error")
                } else {
                    trace.append("diagnostic:\(message)")
                }
            },
            playFailureSound: { _ in trace.append("failure-sound") }))
    }

    private func makeRecordingSession() -> SynchronizedSessionState {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(state.handle(.recordingStarted(sessionID: sessionID)), .applied)
        return state
    }
}

private enum AbortTestPersistenceFailure: Error, Sendable {
    case failed
}

private final class AbortLifecycleTestTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [String] = []
    private var storedAdmissionCount = 0

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedEvents
    }

    var admissionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedAdmissionCount
    }

    func recordAdmission() {
        lock.lock()
        storedAdmissionCount += 1
        storedEvents.append("admitted")
        lock.unlock()
    }

    func append(_ event: String) {
        lock.lock()
        storedEvents.append(event)
        lock.unlock()
    }
}
#endif
