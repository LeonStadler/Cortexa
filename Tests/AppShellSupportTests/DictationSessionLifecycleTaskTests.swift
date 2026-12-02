#if canImport(XCTest)
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationSessionLifecycleTaskTests: XCTestCase {
    func testCancellationAndWaitAreOwnedByLifecycleCoordinator() async {
        let coordinator = makeCoordinator()
        let sessionID = UUID()
        let taskStarted = AsyncStream<Void>.makeStream()
        let taskFinished = AsyncStream<Void>.makeStream()
        var startedIterator = taskStarted.stream.makeAsyncIterator()
        var finishedIterator = taskFinished.stream.makeAsyncIterator()
        await coordinator.registerStartTask(for: sessionID) {
            taskStarted.continuation.yield(())
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                taskFinished.continuation.yield(())
            }
        }
        _ = await startedIterator.next()

        let didCancelTask = await coordinator.cancelStartTask(for: sessionID)
        XCTAssertTrue(didCancelTask)
        await coordinator.waitForStartTask(for: sessionID)
        _ = await finishedIterator.next()

        let foundTaskAfterCompletion = await coordinator.cancelStartTask(for: sessionID)
        XCTAssertFalse(foundTaskAfterCompletion)
    }

    func testWaitingForMissingSessionTaskReturnsImmediately() async {
        let coordinator = makeCoordinator()

        await coordinator.waitForStartTask(for: UUID())
    }

    func testStartOperationFindsItsRegistrationBeforeRunning() async {
        let coordinator = makeCoordinator()
        let sessionID = UUID()
        let registrationResults = AsyncStream<Bool>.makeStream()
        var resultIterator = registrationResults.stream.makeAsyncIterator()

        await coordinator.registerStartTask(for: sessionID) {
            let foundRegisteredTask = await coordinator.cancelStartTask(for: sessionID)
            registrationResults.continuation.yield(foundRegisteredTask)
        }

        let foundRegisteredTask = await resultIterator.next()
        XCTAssertEqual(foundRegisteredTask, true)
        await coordinator.waitForStartTask(for: sessionID)
    }

    func testCompletingReplacedTaskDoesNotRemoveNewTaskForSameSession() async {
        let coordinator = makeCoordinator()
        let sessionID = UUID()
        let oldTaskStarted = AsyncStream<Void>.makeStream()
        let oldTaskRelease = AsyncStream<Void>.makeStream()
        let oldTaskFinished = AsyncStream<Void>.makeStream()
        let newTaskStarted = AsyncStream<Void>.makeStream()
        var oldStartedIterator = oldTaskStarted.stream.makeAsyncIterator()
        var oldFinishedIterator = oldTaskFinished.stream.makeAsyncIterator()
        var newStartedIterator = newTaskStarted.stream.makeAsyncIterator()

        await coordinator.registerStartTask(for: sessionID) {
            oldTaskStarted.continuation.yield(())
            for await _ in oldTaskRelease.stream { break }
            oldTaskFinished.continuation.yield(())
        }
        _ = await oldStartedIterator.next()
        await coordinator.registerStartTask(for: sessionID) {
            newTaskStarted.continuation.yield(())
            try? await Task.sleep(for: .seconds(30))
        }
        _ = await newStartedIterator.next()
        oldTaskRelease.continuation.yield(())
        _ = await oldFinishedIterator.next()

        let cancelledNewSessionTask = await coordinator.cancelStartTask(for: sessionID)
        XCTAssertTrue(cancelledNewSessionTask)
        await coordinator.waitForStartTask(for: sessionID)
        let foundTaskAfterCompletion = await coordinator.cancelStartTask(for: sessionID)
        XCTAssertFalse(foundTaskAfterCompletion)
    }

    func testAbortAdmissionStaysReservedUntilJournalFinishAndRejectsDuplicateAbort() async throws {
        let sessionState = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(sessionState.handle(.recordingStarted(sessionID: sessionID)), .applied)

        let insertionStarted = AsyncStream<Void>.makeStream()
        let insertionRelease = AsyncStream<Void>.makeStream()
        var insertionStartedIterator = insertionStarted.stream.makeAsyncIterator()
        let trace = AbortLifecycleTestTrace()
        let coordinator = makeAbortTestCoordinator(
            sessionState: sessionState,
            sessionID: sessionID,
            insertionStarted: insertionStarted.continuation,
            insertionRelease: insertionRelease.stream,
            trace: trace)

        let abortTask = Task {
            await coordinator.abort(reason: "test failure", requiredActiveSession: nil)
        }
        _ = await insertionStartedIterator.next()
        XCTAssertTrue(sessionState.hasAbortAdmission)

        await coordinator.abort(reason: "duplicate failure", requiredActiveSession: nil)

        XCTAssertTrue(sessionState.hasAbortAdmission)
        XCTAssertEqual(trace.admissionCount, 1)
        XCTAssertEqual(trace.events, ["admitted"])

        insertionRelease.continuation.yield(())
        await abortTask.value

        XCTAssertFalse(sessionState.hasAbortAdmission)
        XCTAssertEqual(trace.events, ["admitted", "journal-finished", "admission-released"])
    }

    private func makeCoordinator() -> DictationSessionLifecycleCoordinator {
        DictationSessionLifecycleCoordinator(operations: DictationSessionLifecycleOperations(
            cleanupIsActive: { false },
            waitForCleanup: {},
            admitCancellation: { _ in false },
            waitForDurableJobStart: { _ in false },
            sessionIsCurrent: { _ in false },
            invalidateLiveInsertion: {},
            waitForInsertion: {},
            cancelSpeech: {},
            markInterrupted: { _ in },
            stopAudioAndDrain: {},
            flushAudioJournal: {},
            cleanupSession: { _ in false },
            finishJournal: { _ in },
            publishDiagnostic: { _ in },
            admitAbort: { _ in nil },
            abortStillOwnsSession: { _ in false },
            clearAbortAdmission: { _ in },
            currentSoundFeedback: { nil },
            markFailed: { _, _ in },
            persistFailed: { _, _ in },
            publishErrorStatus: { _ in },
            playFailureSound: { _ in }))
    }

    private func makeAbortTestCoordinator(
        sessionState: SynchronizedSessionState,
        sessionID: UUID,
        insertionStarted: AsyncStream<Void>.Continuation,
        insertionRelease: AsyncStream<Void>,
        trace: AbortLifecycleTestTrace
    ) -> DictationSessionLifecycleCoordinator {
        DictationSessionLifecycleCoordinator(operations: DictationSessionLifecycleOperations(
            cleanupIsActive: { false },
            waitForCleanup: {},
            admitCancellation: { _ in false },
            waitForDurableJobStart: { _ in false },
            sessionIsCurrent: { _ in true },
            invalidateLiveInsertion: {},
            waitForInsertion: {
                insertionStarted.yield(())
                for await _ in insertionRelease { break }
            },
            cancelSpeech: {},
            markInterrupted: { _ in },
            stopAudioAndDrain: {},
            flushAudioJournal: {},
            cleanupSession: { requestedSessionID in
                guard requestedSessionID == sessionID else { return false }
                sessionState.reset()
                return true
            },
            finishJournal: { _ in trace.append("journal-finished") },
            publishDiagnostic: { _ in },
            admitAbort: { requiredSessionID in
                guard requiredSessionID == nil,
                      let admission = sessionState.reserveAbort(
                        sessionID: sessionID,
                        condition: .currentSession) else { return nil }
                trace.recordAdmission()
                return admission
            },
            abortStillOwnsSession: { sessionState.abortAdmissionIsCurrent($0) },
            clearAbortAdmission: { admission in
                _ = sessionState.releaseAbortAdmission(admission)
                trace.append("admission-released")
            },
            currentSoundFeedback: { nil },
            markFailed: { requestedSessionID, reason in
                guard requestedSessionID == sessionID else { return }
                _ = sessionState.handle(.sessionFailed(sessionID: sessionID, reason: reason))
            },
            persistFailed: { _, _ in },
            publishErrorStatus: { _ in },
            playFailureSound: { _ in }))
    }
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
