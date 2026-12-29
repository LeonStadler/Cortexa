import Foundation
import XCTest
@testable import AppShellSupport

final class SpeechModelRemovalCoordinatorTests: XCTestCase {
    func testBeginReservesUnderSessionLockThenReleasesOutsideAndTokenChecksEnd() throws {
        let sessionLock = NSLock()
        let trace = LockedModelRemovalTrace()
        let coordinator = SpeechModelRemovalCoordinator(
            sessionLock: sessionLock,
            operations: SpeechModelRemovalCoordinatorOperations(
                sessionActivity: {
                    XCTAssertFalse(sessionLock.try())
                    trace.append("activity")
                    return SpeechModelRemovalSessionActivity(isActive: true, isStarting: false)
                },
                reserveRuntime: { request in
                    XCTAssertFalse(sessionLock.try())
                    XCTAssertEqual(request.modelID, "phonon.model")
                    XCTAssertTrue(request.sessionIsActive)
                    XCTAssertFalse(request.sessionIsStarting)
                    trace.append("reserve:\(request.token.uuidString)")
                },
                releaseRuntime: { lease in
                    XCTAssertTrue(sessionLock.try())
                    sessionLock.unlock()
                    trace.append("release:\(lease.token.uuidString)")
                    return true
                },
                endRuntime: { lease in
                    XCTAssertFalse(sessionLock.try())
                    trace.append("end:\(lease.token.uuidString)")
                },
                cancelRuntimeUnload: {
                    XCTAssertTrue(sessionLock.try())
                    sessionLock.unlock()
                    trace.append("cancel-unload")
                },
                rebindCallbacksAfterRelease: {
                    XCTAssertTrue(sessionLock.try())
                    sessionLock.unlock()
                    trace.append("rebind-callbacks")
                }))

        let lease = try coordinator.begin(modelID: "phonon.model")
        XCTAssertEqual(lease.modelID, "phonon.model")
        XCTAssertEqual(trace.snapshot(), [
            "activity",
            "reserve:\(lease.token.uuidString)",
            "cancel-unload",
            "release:\(lease.token.uuidString)",
            "rebind-callbacks"
        ])

        coordinator.end(lease)
        coordinator.end(SpeechModelRemovalLease(modelID: lease.modelID, token: UUID()))
        XCTAssertEqual(trace.snapshot().last, "end:\(lease.token.uuidString)")
        XCTAssertEqual(trace.snapshot().filter { $0.hasPrefix("end:") }.count, 1)
    }

    func testBeginDoesNotRebindCallbacksWhenNoLoadedEngineWasReleased() throws {
        let sessionLock = NSLock()
        let trace = LockedModelRemovalTrace()
        let coordinator = SpeechModelRemovalCoordinator(
            sessionLock: sessionLock,
            operations: SpeechModelRemovalCoordinatorOperations(
                sessionActivity: {
                    SpeechModelRemovalSessionActivity(isActive: false, isStarting: false)
                },
                reserveRuntime: { _ in trace.append("reserve") },
                releaseRuntime: { _ in
                    trace.append("release")
                    return false
                },
                endRuntime: { _ in trace.append("end") },
                cancelRuntimeUnload: { trace.append("cancel-unload") },
                rebindCallbacksAfterRelease: { trace.append("rebind-callbacks") }))

        let lease = try coordinator.begin(modelID: "nvidia.model")

        XCTAssertEqual(trace.snapshot(), ["reserve", "cancel-unload", "release"])
        coordinator.end(lease)
        XCTAssertEqual(trace.snapshot(), ["reserve", "cancel-unload", "release", "end"])
    }

    func testReleaseFailureRollsBackReservationAndDoesNotRebindCallbacks() {
        let sessionLock = NSLock()
        let trace = LockedModelRemovalTrace()
        let expectedError = NSError(domain: "SpeechModelRemoval", code: 9)
        let coordinator = SpeechModelRemovalCoordinator(
            sessionLock: sessionLock,
            operations: SpeechModelRemovalCoordinatorOperations(
                sessionActivity: {
                    SpeechModelRemovalSessionActivity(isActive: false, isStarting: false)
                },
                reserveRuntime: { request in trace.append("reserve:\(request.token.uuidString)") },
                releaseRuntime: { lease in
                    trace.append("release:\(lease.token.uuidString)")
                    throw expectedError
                },
                endRuntime: { lease in trace.append("end:\(lease.token.uuidString)") },
                cancelRuntimeUnload: { trace.append("cancel-unload") },
                rebindCallbacksAfterRelease: { trace.append("rebind-callbacks") }))

        XCTAssertThrowsError(try coordinator.begin(modelID: "whisper.model")) { error in
            XCTAssertEqual(error as NSError, expectedError)
        }

        XCTAssertEqual(trace.snapshot().count, 4)
        let reservedToken = String(trace.snapshot()[0].dropFirst("reserve:".count))
        XCTAssertEqual(trace.snapshot()[1], "cancel-unload")
        XCTAssertEqual(trace.snapshot()[2], "release:\(reservedToken)")
        XCTAssertEqual(trace.snapshot()[3], "end:\(reservedToken)")
    }

    func testAdmissionFailureDoesNotCancelUnloadOrReleaseModel() {
        let sessionLock = NSLock()
        let trace = LockedModelRemovalTrace()
        let expectedError = NSError(domain: "SpeechModelRemoval", code: 1)
        let coordinator = SpeechModelRemovalCoordinator(
            sessionLock: sessionLock,
            operations: SpeechModelRemovalCoordinatorOperations(
                sessionActivity: {
                    SpeechModelRemovalSessionActivity(isActive: true, isStarting: true)
                },
                reserveRuntime: { request in
                    XCTAssertTrue(request.sessionIsActive)
                    XCTAssertTrue(request.sessionIsStarting)
                    trace.append("reserve")
                    throw expectedError
                },
                releaseRuntime: { _ in
                    trace.append("release")
                    return false
                },
                endRuntime: { _ in trace.append("end") },
                cancelRuntimeUnload: { trace.append("cancel-unload") },
                rebindCallbacksAfterRelease: { trace.append("rebind-callbacks") }))

        XCTAssertThrowsError(try coordinator.begin(modelID: "whisper.model")) { error in
            XCTAssertEqual(error as NSError, expectedError)
        }
        XCTAssertEqual(trace.snapshot(), ["reserve"])
    }
}

private final class LockedModelRemovalTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
