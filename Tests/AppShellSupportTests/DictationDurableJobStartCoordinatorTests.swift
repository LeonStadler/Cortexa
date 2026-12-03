import Foundation
import XCTest
@testable import AppShellSupport

final class DictationDurableJobStartCoordinatorTests: XCTestCase {
    func testRejectedAdmissionDoesNotBeginStorage() {
        let storageCalls = LockedInteger()
        let coordinator = makeCoordinator(admission: { _, _, _ in false })

        XCTAssertThrowsError(try coordinator.begin(
            sessionID: UUID(),
            runtimeMode: .streaming,
            beginStorage: { storageCalls.increment() })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(storageCalls.value, 0)
    }

    func testStorageFailureReleasesGateForAnotherStart() throws {
        let sessionID = UUID()
        let storageCalls = LockedInteger()
        let coordinator = makeCoordinator(admission: { _, _, claimGate in claimGate() })

        XCTAssertThrowsError(try coordinator.begin(
            sessionID: sessionID,
            runtimeMode: .finalize,
            beginStorage: {
                storageCalls.increment()
                throw TestStorageError.expected
            }))

        XCTAssertNoThrow(try coordinator.begin(
            sessionID: sessionID,
            runtimeMode: .finalize,
            beginStorage: { storageCalls.increment() }))
        XCTAssertEqual(storageCalls.value, 2)
    }

    func testWaitOnlyObservesTheMatchingSessionStart() async throws {
        let sessionID = UUID()
        let storage = BlockingJobStartStorage()
        let coordinator = makeCoordinator(admission: { _, _, claimGate in claimGate() })
        let startTask = Task.detached {
            try coordinator.begin(
                sessionID: sessionID,
                runtimeMode: .streaming,
                beginStorage: { storage.begin() })
        }

        await storage.waitUntilStarted()
        let unrelatedSessionWaited = await coordinator.waitForCompletion(sessionID: UUID())
        XCTAssertFalse(unrelatedSessionWaited)

        let releaseTask = Task.detached {
            try? await Task.sleep(nanoseconds: 20_000_000)
            storage.release()
        }
        let matchingSessionWaited = await coordinator.waitForCompletion(sessionID: sessionID)
        XCTAssertTrue(matchingSessionWaited)
        try await startTask.value
        await releaseTask.value
    }

    private func makeCoordinator(
        admission: @escaping @Sendable (UUID, DictationMode, @escaping @Sendable () -> Bool) -> Bool
    ) -> DictationDurableJobStartCoordinator {
        DictationDurableJobStartCoordinator(
            operations: DictationDurableJobStartOperations(admitAndClaimStart: admission))
    }
}

private enum TestStorageError: Error {
    case expected
}

private final class LockedInteger: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func increment() {
        lock.lock()
        storedValue += 1
        lock.unlock()
    }
}

private final class BlockingJobStartStorage: @unchecked Sendable {
    private let lock = NSLock()
    private let releaseGate = DispatchSemaphore(value: 0)
    private var hasStarted = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []

    func begin() {
        let waiters = withLock { () -> [CheckedContinuation<Void, Never>] in
            hasStarted = true
            let currentWaiters = startedWaiters
            startedWaiters.removeAll()
            return currentWaiters
        }
        waiters.forEach { $0.resume() }
        releaseGate.wait()
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let shouldResume = withLock { () -> Bool in
                guard !hasStarted else { return true }
                startedWaiters.append(continuation)
                return false
            }
            if shouldResume { continuation.resume() }
        }
    }

    func release() {
        releaseGate.signal()
    }

    private func withLock<Value>(_ operation: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}
