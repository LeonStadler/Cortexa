import XCTest
@testable import AppShellSupport

final class SessionCleanupGateTests: XCTestCase {
    func testCleanupGateRequiresJournalFinishRegistrationBeforeRelease() {
        let gate = SessionCleanupGate()
        let sessionID = UUID()
        var journalFinishWasRegistered = false

        XCTAssertTrue(gate.claim(sessionID: sessionID))
        XCTAssertTrue(gate.isActive)
        XCTAssertFalse(gate.claim(sessionID: UUID()))
        XCTAssertFalse(gate.release(sessionID: sessionID))
        XCTAssertTrue(gate.isActive)

        XCTAssertTrue(gate.registerJournalFinish(sessionID: sessionID) {
            journalFinishWasRegistered = true
        })
        XCTAssertTrue(journalFinishWasRegistered)
        XCTAssertFalse(gate.registerJournalFinish(sessionID: sessionID) {})
        XCTAssertFalse(gate.release(sessionID: UUID()))
        XCTAssertTrue(gate.release(sessionID: sessionID))
        XCTAssertFalse(gate.isActive)
    }
}
