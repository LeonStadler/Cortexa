import ASRCore
import Foundation
import XCTest
@testable import AudioCore

final class AudioCaptureStartPermitTests: XCTestCase {
    func testLateRollbackCannotStopReplacementCapture() {
        var generation = CaptureActivationGeneration()
        let first = generation.next()
        XCTAssertTrue(generation.acceptsStop(expected: first))
        let replacement = generation.next()
        XCTAssertFalse(generation.acceptsStop(expected: first))
        XCTAssertTrue(generation.acceptsStop(expected: replacement))
        XCTAssertTrue(generation.acceptsStop(expected: nil))
    }

    func testAdapterRejectsCancelledWrongSessionOrReusedPermitBeforeOpeningAudio() throws {
        let service = AVAudioCaptureService()
        let cancelled = AudioCaptureStartPermit(sessionID: UUID())
        cancelled.cancel()
        XCTAssertThrowsError(try service.start(permit: cancelled, sessionID: cancelled.sessionID)) { error in
            XCTAssertTrue(error is CancellationError)
        }
        let other = AudioCaptureStartPermit(sessionID: UUID())
        XCTAssertThrowsError(try service.start(permit: other, sessionID: UUID())) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .wrongSession)
        }
        try performCaptureActivation(permit: other, sessionID: other.sessionID, start: {}, rollback: {})
        XCTAssertThrowsError(try service.start(permit: other, sessionID: other.sessionID)) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .alreadyUsed)
        }
    }

    func testCancellationBeforeStartNeverCallsAdapter() throws {
        let permit = AudioCaptureStartPermit(sessionID: UUID())
        permit.cancel()
        XCTAssertThrowsError(try performCaptureActivation(permit: permit, sessionID: permit.sessionID, start: {
            XCTFail("A cancelled capture attempt must not start the adapter.")
        }, rollback: { XCTFail("No started adapter needs rollback.") })) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCancellationDuringBlockingStartIsObservedOnlyAfterStartReturns() async throws {
        let permit = AudioCaptureStartPermit(sessionID: UUID())
        let entered = expectation(description: "adapter start entered")
        let release = DispatchSemaphore(value: 0)
        let rolledBack = expectation(description: "started capture rolled back")
        let start = Task.detached {
            try performCaptureActivation(permit: permit, sessionID: permit.sessionID, start: {
                entered.fulfill()
                release.wait()
            }, rollback: { rolledBack.fulfill() })
        }
        await fulfillment(of: [entered], timeout: 2)
        permit.cancel()
        XCTAssertTrue(permit.isCancelled)
        release.signal()
        do {
            try await start.value
            XCTFail("A cancelled activation must report cancellation after rollback.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        await fulfillment(of: [rolledBack], timeout: 2)
    }

    func testCancellationDoesNotAffectAnotherSessionAndStartErrorsPropagate() throws {
        let oldPermit = AudioCaptureStartPermit(sessionID: UUID())
        let newPermit = AudioCaptureStartPermit(sessionID: UUID())
        oldPermit.cancel()
        XCTAssertFalse(newPermit.isCancelled)
        try performCaptureActivation(permit: newPermit, sessionID: newPermit.sessionID, start: {}, rollback: {})
        XCTAssertThrowsError(try performCaptureActivation(permit: newPermit, sessionID: newPermit.sessionID, start: {}, rollback: {})) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .alreadyUsed)
        }
        let failurePermit = AudioCaptureStartPermit(sessionID: UUID())
        XCTAssertThrowsError(try performCaptureActivation(permit: failurePermit, sessionID: failurePermit.sessionID, start: {
            throw CapturePermitTestError.startFailed
        }, rollback: {})) { error in
            XCTAssertEqual(error as? CapturePermitTestError, .startFailed)
        }
    }

    func testPermitRejectsAnotherSessionAndReportsRollbackFailure() throws {
        let permit = AudioCaptureStartPermit(sessionID: UUID())
        XCTAssertThrowsError(try performCaptureActivation(permit: permit, sessionID: UUID(), start: {}, rollback: {})) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .wrongSession)
        }
        XCTAssertThrowsError(try performCaptureActivation(permit: permit, sessionID: permit.sessionID, start: {
            permit.cancel()
        }, rollback: {
            throw CapturePermitTestError.rollbackFailed
        })) { error in
            XCTAssertEqual(error as? CapturePermitTestError, .rollbackFailed)
        }
    }
}

private enum CapturePermitTestError: Error {
    case startFailed
    case rollbackFailed
}
