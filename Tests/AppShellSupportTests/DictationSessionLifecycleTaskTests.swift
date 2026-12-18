#if canImport(XCTest)
import Foundation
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

    private func makeCoordinator() -> DictationSessionLifecycleCoordinator {
        DictationSessionLifecycleCoordinator(operations: DictationSessionLifecycleOperations(
            cleanupIsActive: { false },
            waitForCleanup: {},
            stopActiveSession: { _ in },
            startSession: { _ in },
            publishStatus: { _, _ in },
            publishDebug: { _ in },
            waitForJournalFinish: {},
            admitCancellation: { _ in false },
            waitForDurableJobStart: { _ in false },
            sessionIsCurrent: { _ in false },
            invalidateLiveInsertion: {},
            waitForInsertion: {},
            cancelSpeech: { _ in },
            markInterrupted: { _ in },
            stopAudioAndDrain: {},
            waitForCaptureStartCompletion: { _ in },
            flushAudioJournal: {},
            cleanupSession: { _ in false },
            finishJournal: { _ in },
            publishDiagnostic: { _ in }), commandState: DictationSessionOwner())
    }
}
#endif
