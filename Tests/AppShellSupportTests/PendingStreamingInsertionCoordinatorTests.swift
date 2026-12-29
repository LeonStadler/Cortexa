import Foundation
import XCTest
@testable import AppShellSupport

final class PendingStreamingInsertionCoordinatorTests: XCTestCase {
    func testCoordinatorAllowsOnlyOnePendingWorker() async {
        let coordinator = PendingStreamingInsertionCoordinator()
        let firstRetry = expectation(description: "First worker retries")
        let sessionID = UUID()

        XCTAssertTrue(coordinator.schedule(
            sessionID: sessionID,
            pollNanoseconds: 1_000_000,
            shouldContinue: { _ in true },
            retry: { _ in firstRetry.fulfill() }
        ))
        XCTAssertFalse(coordinator.schedule(
            sessionID: UUID(),
            pollNanoseconds: 1_000_000,
            shouldContinue: { _ in true },
            retry: { _ in XCTFail("A second pending worker must not be started") }
        ))

        await fulfillment(of: [firstRetry], timeout: 2)
        coordinator.cancel()
    }

    func testCancelledWorkerCannotRetryOrClearNewSessionWorker() async {
        let coordinator = PendingStreamingInsertionCoordinator()
        let newSessionRetry = expectation(description: "New session worker retries")
        let oldSessionRetryCount = LockedRetryCount()
        let oldSessionID = UUID()
        let newSessionID = UUID()

        XCTAssertTrue(coordinator.schedule(
            sessionID: oldSessionID,
            pollNanoseconds: 10_000_000_000,
            shouldContinue: { _ in true },
            retry: { _ in oldSessionRetryCount.increment() }
        ))
        coordinator.cancel()

        XCTAssertTrue(coordinator.schedule(
            sessionID: newSessionID,
            pollNanoseconds: 1_000_000,
            shouldContinue: { candidateID in candidateID == newSessionID },
            retry: { candidateID in
                XCTAssertEqual(candidateID, newSessionID)
                newSessionRetry.fulfill()
            }
        ))

        await fulfillment(of: [newSessionRetry], timeout: 2)
        XCTAssertEqual(oldSessionRetryCount.value, 0)
        coordinator.cancel()
    }

    func testWorkerStopsWhenItsSessionIsNoLongerCurrent() async throws {
        let coordinator = PendingStreamingInsertionCoordinator()
        let currentSessionID = UUID()
        let retryCount = LockedRetryCount()

        XCTAssertTrue(coordinator.schedule(
            sessionID: UUID(),
            pollNanoseconds: 1_000_000,
            shouldContinue: { candidateID in candidateID == currentSessionID },
            retry: { _ in retryCount.increment() }
        ))
        try await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertEqual(retryCount.value, 0)
        coordinator.cancel()
    }
}

private final class LockedRetryCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
