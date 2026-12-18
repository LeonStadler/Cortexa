import Foundation
import XCTest
@testable import AppShellSupport

final class DictationCaptureStartGateTests: XCTestCase {
    func testInvalidationCancelsTheExactSessionPermit() throws {
        let gate = DictationCaptureStartGate()
        let session = UUID()
        let token = try XCTUnwrap(gate.begin(sessionID: session))
        let permit = try XCTUnwrap(gate.permit(sessionID: session))
        XCTAssertEqual(permit.sessionID, session)
        XCTAssertNil(gate.permit(sessionID: UUID()))
        XCTAssertEqual(gate.invalidate(sessionID: session), token)
        XCTAssertTrue(permit.isCancelled)
        XCTAssertNil(gate.permit(sessionID: session))
        XCTAssertTrue(gate.finishCleanup(token))
    }

    func testInvalidatedStartBlocksNewStartsUntilActivationAndCleanupFinish() async throws {
        let gate = DictationCaptureStartGate()
        let session = UUID()
        let token = try XCTUnwrap(gate.begin(sessionID: session))
        XCTAssertTrue(gate.beginActivation(token))
        let activation = AsyncStream<Void>.makeStream()
        let cleanup = AsyncStream<Void>.makeStream()
        let activationReturned = expectation(description: "capture activation returned")
        let starter = Task {
            for await _ in activation.stream { break }
            activationReturned.fulfill()
            XCTAssertTrue(gate.activationReturned(token))
            switch gate.completeActivation(token) {
            case .cleanupRequired:
                for await _ in cleanup.stream { break }
                return gate.finishCleanup(token)
            case .accepted:
                return true
            case .stale:
                return false
            }
        }
        XCTAssertEqual(gate.invalidate(sessionID: session), token)
        XCTAssertFalse(gate.isValid(token))
        XCTAssertNil(gate.begin(sessionID: UUID()))

        let first = expectation(description: "first stop waits for cleanup")
        let second = expectation(description: "second stop waits for cleanup")
        let waitA = Task { await gate.waitForCompletion(token); first.fulfill() }
        let waitB = Task { await gate.waitForCompletion(token); second.fulfill() }
        let completed = CaptureStartCompletionFlag()
        let observer = Task {
            await waitA.value
            completed.set()
        }
        let deadline = Date().addingTimeInterval(2)
        while gate.pendingWaiterCount < 2 && Date() < deadline { await Task.yield() }
        XCTAssertEqual(gate.pendingWaiterCount, 2)
        XCTAssertFalse(completed.value)
        activation.continuation.yield(())
        await fulfillment(of: [activationReturned], timeout: 2)
        XCTAssertFalse(completed.value)
        cleanup.continuation.yield(())
        let finished = await starter.value
        XCTAssertTrue(finished)
        await fulfillment(of: [first, second], timeout: 2)
        await waitA.value
        await waitB.value
        await observer.value
        XCTAssertNil(gate.begin(sessionID: session))
        XCTAssertNotNil(gate.begin(sessionID: UUID()))
    }

    func testStaleTokenAndWrongSessionCannotAffectNewReservation() throws {
        let gate = DictationCaptureStartGate()
        let oldSession = UUID()
        let old = try XCTUnwrap(gate.begin(sessionID: oldSession))
        XCTAssertNil(gate.invalidate(sessionID: UUID()))
        XCTAssertTrue(gate.isValid(old))
        XCTAssertTrue(gate.beginActivation(old))
        XCTAssertTrue(gate.activationReturned(old))
        XCTAssertEqual(gate.completeActivation(old), .accepted)
        let current = try XCTUnwrap(gate.begin(sessionID: UUID()))
        XCTAssertEqual(gate.completeActivation(old), .stale)
        XCTAssertNil(gate.invalidate(sessionID: oldSession))
        XCTAssertTrue(gate.isValid(current))
        XCTAssertTrue(gate.beginActivation(current))
        XCTAssertTrue(gate.activationReturned(current))
        XCTAssertEqual(gate.completeActivation(current), .accepted)
    }

    func testInFlightStartCannotReleaseReservationBeforeReturning() throws {
        let gate = DictationCaptureStartGate()
        let session = UUID()
        let token = try XCTUnwrap(gate.begin(sessionID: session))
        XCTAssertTrue(gate.beginActivation(token))
        XCTAssertEqual(gate.invalidate(sessionID: session), token)
        XCTAssertFalse(gate.finishCleanup(token))
        XCTAssertNil(gate.begin(sessionID: UUID()))
        XCTAssertTrue(gate.activationReturned(token))
        XCTAssertEqual(gate.completeActivation(token), .cleanupRequired)
        XCTAssertTrue(gate.finishCleanup(token))
        XCTAssertNotNil(gate.begin(sessionID: UUID()))
    }

    func testInvalidationBeforeAdapterStartPreventsActivation() throws {
        let gate = DictationCaptureStartGate()
        let session = UUID()
        let token = try XCTUnwrap(gate.begin(sessionID: session))
        XCTAssertEqual(gate.invalidate(sessionID: session), token)
        XCTAssertFalse(gate.beginActivation(token))
        XCTAssertTrue(gate.finishCleanup(token))
        XCTAssertNil(gate.begin(sessionID: session))
    }

    func testFailedActivationMustReturnBeforeCleanup() throws {
        let gate = DictationCaptureStartGate()
        let token = try XCTUnwrap(gate.begin(sessionID: UUID()))
        XCTAssertTrue(gate.beginActivation(token))
        XCTAssertFalse(gate.finishCleanup(token))
        XCTAssertTrue(gate.activationReturned(token))
        XCTAssertFalse(gate.beginActivation(token))
        XCTAssertTrue(gate.finishCleanup(token))
    }
}

private final class CaptureStartCompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return stored }
    func set() { lock.lock(); stored = true; lock.unlock() }
}
