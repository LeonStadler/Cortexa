import ASRCore
import Foundation
import XCTest
@testable import AudioCore

final class AudioCaptureStartPermitTests: XCTestCase {
    func testLateCancelledActivationDoesNotStopReplacementSession() async throws {
        let capture = CaptureGenerationHarness()
        let permit = AudioCaptureStartPermit(sessionID: UUID())
        let firstStarted = expectation(description: "first activation started")
        let finishFirstStart = DispatchSemaphore(value: 0)
        let first = Task.detached {
            try performCaptureActivation(permit: permit, sessionID: permit.sessionID, start: {
                let id = capture.start()
                firstStarted.fulfill()
                finishFirstStart.wait()
                return id
            }, rollback: { capture.stop(expected: $0) })
        }
        await fulfillment(of: [firstStarted], timeout: 2)
        permit.cancel()
        capture.stop(expected: nil)
        let replacement = capture.start()
        finishFirstStart.signal()
        do {
            _ = try await first.value
            XCTFail("The first activation was cancelled.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(capture.isActive(expected: replacement))
    }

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
        let service: any AudioCapture = AVAudioCaptureService()
        let cancelled = AudioCaptureStartPermit(sessionID: UUID())
        cancelled.cancel()
        XCTAssertThrowsError(try service.start(permit: cancelled, sessionID: cancelled.sessionID)) { error in
            XCTAssertTrue(error is CancellationError)
        }
        let other = AudioCaptureStartPermit(sessionID: UUID())
        XCTAssertThrowsError(try service.start(permit: other, sessionID: UUID())) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .wrongSession)
        }
        try performCaptureActivation(permit: other, sessionID: other.sessionID, start: { CaptureActivationID(generation: 1) }, rollback: { _ in })
        XCTAssertThrowsError(try service.start(permit: other, sessionID: other.sessionID)) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .alreadyUsed)
        }
    }

    func testCancellationBeforeStartNeverCallsAdapter() throws {
        let permit = AudioCaptureStartPermit(sessionID: UUID())
        permit.cancel()
        XCTAssertThrowsError(try performCaptureActivation(permit: permit, sessionID: permit.sessionID, start: {
            XCTFail("A cancelled capture attempt must not start the adapter.")
            return CaptureActivationID(generation: 1)
        }, rollback: { _ in XCTFail("No started adapter needs rollback.") })) { error in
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
                return CaptureActivationID(generation: 1)
            }, rollback: { _ in rolledBack.fulfill() })
        }
        await fulfillment(of: [entered], timeout: 2)
        permit.cancel()
        XCTAssertTrue(permit.isCancelled)
        release.signal()
        do {
            _ = try await start.value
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
        try performCaptureActivation(permit: newPermit, sessionID: newPermit.sessionID, start: { CaptureActivationID(generation: 1) }, rollback: { _ in })
        XCTAssertThrowsError(try performCaptureActivation(permit: newPermit, sessionID: newPermit.sessionID, start: { CaptureActivationID(generation: 2) }, rollback: { _ in })) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .alreadyUsed)
        }
        let failurePermit = AudioCaptureStartPermit(sessionID: UUID())
        XCTAssertThrowsError(try performCaptureActivation(permit: failurePermit, sessionID: failurePermit.sessionID, start: {
            throw CapturePermitTestError.startFailed
        }, rollback: { _ in })) { error in
            XCTAssertEqual(error as? CapturePermitTestError, .startFailed)
        }
    }

    func testPermitRejectsAnotherSessionAndReportsRollbackFailure() throws {
        let permit = AudioCaptureStartPermit(sessionID: UUID())
        XCTAssertThrowsError(try performCaptureActivation(permit: permit, sessionID: UUID(), start: { CaptureActivationID(generation: 1) }, rollback: { _ in })) { error in
            XCTAssertEqual(error as? AudioCaptureStartPermitError, .wrongSession)
        }
        XCTAssertThrowsError(try performCaptureActivation(permit: permit, sessionID: permit.sessionID, start: {
            permit.cancel()
            return CaptureActivationID(generation: 1)
        }, rollback: { _ in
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

private final class CaptureGenerationHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = CaptureActivationGeneration()
    private var active = false

    func start() -> CaptureActivationID {
        lock.lock()
        defer { lock.unlock() }
        active = true
        return generation.next()
    }

    func stop(expected: CaptureActivationID?) {
        lock.lock()
        defer { lock.unlock() }
        if generation.acceptsStop(expected: expected) { active = false }
    }

    func isActive(expected: CaptureActivationID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active && generation.acceptsStop(expected: expected)
    }
}
