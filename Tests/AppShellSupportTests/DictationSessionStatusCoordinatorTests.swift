import Foundation
import XCTest
@testable import AppShellSupport

final class DictationSessionStatusCoordinatorTests: XCTestCase {
    func testTypedStatusesPreserveExistingPresentationValuesAndTerminalRules() {
        XCTAssertEqual(DictationRuntimeStatus.idle.displayValue, "Idle")
        XCTAssertEqual(DictationRuntimeStatus.recording.displayValue, "Recording")
        XCTAssertEqual(DictationRuntimeStatus.error.displayValue, "Error")
        XCTAssertEqual(
            DictationRuntimeStatus.preparingSpeechModel.displayValue,
            "Preparing speech model")
        XCTAssertTrue(DictationRuntimeStatus.idle.isTerminal)
        XCTAssertTrue(DictationRuntimeStatus.error.isTerminal)
        XCTAssertFalse(DictationRuntimeStatus.recording.isTerminal)
        XCTAssertFalse(DictationRuntimeStatus.preparingSpeechModel.isTerminal)
    }

    func testBeginningSessionInvalidatesEarlierGeneration() {
        let coordinator = DictationSessionStatusCoordinator()
        let first = UUID()
        let second = UUID()
        coordinator.begin(sessionID: first)
        let firstGeneration = coordinator.currentGeneration()

        coordinator.begin(sessionID: second)

        XCTAssertFalse(coordinator.isCurrent(generation: firstGeneration))
        XCTAssertNil(coordinator.recordStatus(.recording, sessionID: first))
        XCTAssertNotNil(coordinator.recordStatus(.recording, sessionID: second))
    }

    func testTerminalStatusRejectsLaterNonterminalUpdates() {
        let coordinator = DictationSessionStatusCoordinator()
        let sessionID = UUID()
        coordinator.begin(sessionID: sessionID)

        let terminalGeneration = coordinator.recordStatus(.idle, sessionID: sessionID)

        XCTAssertNotNil(terminalGeneration)
        XCTAssertNil(coordinator.recordStatus(.recording, sessionID: sessionID))
    }

    func testCleanupInvalidatesQueuedNonterminalStatus() throws {
        let coordinator = DictationSessionStatusCoordinator()
        let sessionID = UUID()
        coordinator.begin(sessionID: sessionID)
        let queuedGeneration = try XCTUnwrap(
            coordinator.recordStatus(.recording, sessionID: sessionID))

        coordinator.markTerminal(sessionID: sessionID)

        XCTAssertFalse(coordinator.isCurrent(sessionID: sessionID, generation: queuedGeneration))
        XCTAssertNil(coordinator.recordStatus(.preparingSpeechModel, sessionID: sessionID))
        XCTAssertNotNil(coordinator.recordStatus(.idle, sessionID: sessionID))
    }

    func testQueuedStatusRequiresSameSessionAndGeneration() {
        let coordinator = DictationSessionStatusCoordinator()
        let first = UUID()
        let second = UUID()
        coordinator.begin(sessionID: first)
        let firstStatusGeneration = coordinator.recordStatus(.recording, sessionID: first)

        coordinator.begin(sessionID: second)

        XCTAssertFalse(
            coordinator.isCurrent(sessionID: first, generation: firstStatusGeneration ?? 0))
        XCTAssertTrue(
            coordinator.isCurrent(sessionID: second, generation: coordinator.currentGeneration()))
    }
}
