#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationSessionLifecycleTaskTests: XCTestCase {
    func testCancellationAndWaitAreOwnedByLifecycleCoordinator() async {
        let coordinator = makeCoordinator()
        let sessionID = UUID()
        let task = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(30))
        }
        await coordinator.registerStartTask(task, for: sessionID)

        let didCancelTask = await coordinator.cancelStartTask(for: sessionID)
        XCTAssertTrue(didCancelTask)
        await coordinator.waitForStartTask(for: sessionID)

        let foundTaskAfterCompletion = await coordinator.cancelStartTask(for: sessionID)
        XCTAssertFalse(foundTaskAfterCompletion)
    }

    func testWaitingForMissingSessionTaskReturnsImmediately() async {
        let coordinator = makeCoordinator()

        await coordinator.waitForStartTask(for: UUID())
    }

    func testCompletingReplacedTaskDoesNotRemoveNewTaskForSameSession() async {
        let coordinator = makeCoordinator()
        let sessionID = UUID()
        let oldTaskCompletion = AsyncStream<Void>.makeStream()
        let oldTask = Task<Void, Never> {
            for await _ in oldTaskCompletion.stream { break }
        }
        let newTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(30))
        }

        await coordinator.registerStartTask(oldTask, for: sessionID)
        await coordinator.registerStartTask(newTask, for: sessionID)
        oldTaskCompletion.continuation.yield(())
        await oldTask.value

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
            clearAbortAdmission: {},
            currentSoundFeedback: { nil },
            markFailed: { _, _ in },
            persistFailed: { _, _ in },
            publishErrorStatus: { _ in },
            playFailureSound: { _ in }))
    }
}
#endif
