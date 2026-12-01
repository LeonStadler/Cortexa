import Foundation
import XCTest
@testable import SessionCore

final class SynchronizedSessionStateTests: XCTestCase {
    func testHandleAndSnapshotExposeOneConsistentSessionState() {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        let bindingID = UUID()

        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(
            state.handle(.targetCaptured(sessionID: sessionID, bindingID: bindingID)),
            .applied)

        let snapshot = state.snapshot()
        XCTAssertEqual(snapshot.sessionID, sessionID)
        XCTAssertEqual(snapshot.state, .recording)
        XCTAssertEqual(snapshot.mode, .streamingInsert)
        XCTAssertEqual(snapshot.targetBindingID, bindingID)
    }

    func testResetClearsSessionAndAllowsNewStart() {
        let state = SynchronizedSessionState()
        let firstID = UUID()
        let secondID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: firstID, mode: .finalizeInsert)),
            .applied)

        state.reset()

        XCTAssertNil(state.snapshot().sessionID)
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: secondID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(state.snapshot().sessionID, secondID)
    }

    func testConcurrentStartRequestsAcceptOnlyOneSession() {
        let state = SynchronizedSessionState()
        let resultLock = NSLock()
        var appliedCount = 0

        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            let disposition = state.handle(
                .startRequested(sessionID: UUID(), mode: .streamingInsert))
            if disposition == .applied {
                resultLock.lock()
                appliedCount += 1
                resultLock.unlock()
            }
        }

        XCTAssertEqual(appliedCount, 1)
    }

    func testSessionBoundHandleRejectsEventsFromPreviousSession() {
        let state = SynchronizedSessionState()
        let previousSessionID = UUID()
        let activeSessionID = UUID()

        XCTAssertEqual(
            state.handle(.startRequested(sessionID: activeSessionID, mode: .streamingInsert)),
            .applied
        )

        XCTAssertEqual(
            state.handle(
                .cancelRequested(sessionID: previousSessionID),
                forSessionID: previousSessionID
            ),
            .ignoredStaleSession
        )
        XCTAssertEqual(state.snapshot().sessionID, activeSessionID)
        XCTAssertEqual(state.snapshot().state, .armingTarget)
    }

    func testAcceptsStartTaskRequiresMatchingArmingSession() {
        let state = SynchronizedSessionState()
        let sessionID = UUID()

        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied
        )
        XCTAssertTrue(state.acceptsStartTask(sessionID: sessionID))
        XCTAssertFalse(state.acceptsStartTask(sessionID: UUID()))

        XCTAssertEqual(state.handle(.cancelRequested(sessionID: sessionID)), .applied)
        XCTAssertFalse(state.acceptsStartTask(sessionID: sessionID))
    }
}
