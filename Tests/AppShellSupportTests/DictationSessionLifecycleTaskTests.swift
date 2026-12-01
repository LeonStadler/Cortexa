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

    func testCompletingOldSessionTaskDoesNotAffectNewSessionTask() async {
        let coordinator = makeCoordinator()
        let oldSessionID = UUID()
        let newSessionID = UUID()
        let oldTask = Task<Void, Never> {}
        let newTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(30))
        }

        await coordinator.registerStartTask(oldTask, for: oldSessionID)
        await coordinator.registerStartTask(newTask, for: newSessionID)
        await coordinator.waitForStartTask(for: oldSessionID)

        let cancelledNewSessionTask = await coordinator.cancelStartTask(for: newSessionID)
        XCTAssertTrue(cancelledNewSessionTask)
        await coordinator.waitForStartTask(for: newSessionID)
        let foundTaskAfterCompletion = await coordinator.cancelStartTask(for: newSessionID)
        XCTAssertFalse(foundTaskAfterCompletion)
    }

    private func makeCoordinator() -> DictationSessionLifecycleCoordinator {
        DictationSessionLifecycleCoordinator(operations: DictationSessionLifecycleOperations(
            cleanupIsActive: { false },
            waitForCleanup: {},
            admitCancellation: { _ in false },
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
