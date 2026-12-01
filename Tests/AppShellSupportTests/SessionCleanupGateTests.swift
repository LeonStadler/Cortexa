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

    func testWaitUntilInactiveResumesOnlyAfterRegisteredCleanupRelease() async throws {
        let gate = SessionCleanupGate()
        let sessionID = UUID()
        let completion = CleanupGateWaiterCompletion()
        XCTAssertTrue(gate.claim(sessionID: sessionID))

        let waiter = Task {
            await gate.waitUntilInactive()
            await completion.markResumed()
        }
        try await Task.sleep(for: .milliseconds(20))

        let resumedBeforeRelease = await completion.isResumed()
        XCTAssertFalse(resumedBeforeRelease)
        XCTAssertFalse(gate.release(sessionID: sessionID))

        XCTAssertTrue(gate.registerJournalFinish(sessionID: sessionID) {})
        XCTAssertTrue(gate.release(sessionID: sessionID))
        await waiter.value

        let resumedAfterRelease = await completion.isResumed()
        XCTAssertTrue(resumedAfterRelease)
    }
}

private actor CleanupGateWaiterCompletion {
    private var resumed = false

    func markResumed() {
        resumed = true
    }

    func isResumed() -> Bool {
        resumed
    }
}
