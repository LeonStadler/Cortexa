#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationStartTaskCoordinatorTests: XCTestCase {
    func testCancellationIsOwnedAndReportedBySessionID() async {
        let coordinator = DictationStartTaskCoordinator()
        let sessionID = UUID()
        let task = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(30))
        }
        await coordinator.register(task, for: sessionID)

        let didCancelTask = await coordinator.cancelTask(for: sessionID)
        XCTAssertTrue(didCancelTask)
        await coordinator.waitForTask(for: sessionID)

        let foundTaskAfterCompletion = await coordinator.cancelTask(for: sessionID)
        XCTAssertFalse(foundTaskAfterCompletion)
    }

    func testWaitingForMissingSessionTaskReturnsImmediately() async {
        let coordinator = DictationStartTaskCoordinator()

        await coordinator.waitForTask(for: UUID())
    }
}
#endif
