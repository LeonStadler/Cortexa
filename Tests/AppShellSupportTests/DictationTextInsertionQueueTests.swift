import Foundation
import XCTest
@testable import AppShellSupport

final class DictationTextInsertionQueueTests: XCTestCase {
    func testQueueSerializesOperationsAndDrainsAtAnOrderedBarrier() async {
        let queue = DictationTextInsertionQueue(label: "dictation.text-insertion.contract-test")
        let trace = InsertionQueueTrace()
        let completed = expectation(description: "all operations are enqueued")

        queue.enqueue {
            trace.record("first", isOnQueue: queue.isExecutingOnCurrentQueue())
        }
        queue.enqueue {
            trace.record("second", isOnQueue: queue.isExecutingOnCurrentQueue())
            completed.fulfill()
        }

        await fulfillment(of: [completed], timeout: 1)
        await queue.waitUntilIdle()

        XCTAssertEqual(trace.values, ["first", "second"])
        XCTAssertEqual(trace.queueOwnershipValues, [true, true])
    }
}

private final class InsertionQueueTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [String] = []
    private var storedQueueOwnershipValues: [Bool] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    var queueOwnershipValues: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return storedQueueOwnershipValues
    }

    func record(_ value: String, isOnQueue: Bool) {
        lock.lock()
        storedValues.append(value)
        storedQueueOwnershipValues.append(isOnQueue)
        lock.unlock()
    }
}
