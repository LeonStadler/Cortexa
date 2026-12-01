import Foundation
import XCTest
@testable import AppShellSupport

final class DictationSessionStatusCoordinatorTests: XCTestCase {
    func testBeginningSessionInvalidatesEarlierGeneration() {
        let coordinator = DictationSessionStatusCoordinator()
        let first = UUID()
        let second = UUID()
        coordinator.begin(sessionID: first)
        let firstGeneration = coordinator.currentGeneration()

        coordinator.begin(sessionID: second)

        XCTAssertFalse(coordinator.isCurrent(generation: firstGeneration))
        XCTAssertNil(coordinator.recordStatus("Recording", sessionID: first))
        XCTAssertNotNil(coordinator.recordStatus("Recording", sessionID: second))
    }

    func testTerminalStatusRejectsLaterNonterminalUpdates() {
        let coordinator = DictationSessionStatusCoordinator()
        let sessionID = UUID()
        coordinator.begin(sessionID: sessionID)

        let terminalGeneration = coordinator.recordStatus("Idle", sessionID: sessionID)

        XCTAssertNotNil(terminalGeneration)
        XCTAssertNil(coordinator.recordStatus("Recording", sessionID: sessionID))
    }

    func testCleanupInvalidatesQueuedNonterminalStatus() throws {
        let coordinator = DictationSessionStatusCoordinator()
        let sessionID = UUID()
        coordinator.begin(sessionID: sessionID)
        let queuedGeneration = try XCTUnwrap(
            coordinator.recordStatus("Recording", sessionID: sessionID))

        coordinator.markTerminal(sessionID: sessionID)

        XCTAssertFalse(coordinator.isCurrent(sessionID: sessionID, generation: queuedGeneration))
        XCTAssertNil(coordinator.recordStatus("Preparing speech model", sessionID: sessionID))
        XCTAssertNotNil(coordinator.recordStatus("Idle", sessionID: sessionID))
    }

    func testQueuedStatusRequiresSameSessionAndGeneration() {
        let coordinator = DictationSessionStatusCoordinator()
        let first = UUID()
        let second = UUID()
        coordinator.begin(sessionID: first)
        let firstStatusGeneration = coordinator.recordStatus("Recording", sessionID: first)

        coordinator.begin(sessionID: second)

        XCTAssertFalse(
            coordinator.isCurrent(sessionID: first, generation: firstStatusGeneration ?? 0))
        XCTAssertTrue(
            coordinator.isCurrent(sessionID: second, generation: coordinator.currentGeneration()))
    }
}
