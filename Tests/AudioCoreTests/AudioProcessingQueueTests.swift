import Foundation
import XCTest
@testable import AudioCore

final class AudioProcessingQueueTests: XCTestCase {
    func testWaitUntilIdleWaitsForEarlierQueuedOperationsInOrder() async throws {
        let queue = AudioProcessingQueue(
            label: "AudioProcessingQueueTests.ordered-drain",
            qos: .userInitiated)
        let firstOperationStarted = expectation(description: "first operation starts")
        let releaseFirstOperation = DispatchSemaphore(value: 0)
        let recorder = AudioProcessingQueueRecorder()

        queue.enqueue {
            recorder.record(1, isOnQueue: queue.isExecutingOnCurrentQueue())
            firstOperationStarted.fulfill()
            releaseFirstOperation.wait()
        }
        await fulfillment(of: [firstOperationStarted], timeout: 2)

        queue.enqueue {
            recorder.record(2, isOnQueue: queue.isExecutingOnCurrentQueue())
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            releaseFirstOperation.signal()
        }

        await queue.waitUntilIdle()

        XCTAssertEqual(recorder.values, [1, 2])
        XCTAssertEqual(recorder.queueOwnership, [true, true])
    }

    func testSynchronousDrainWaitsUntilEnqueuedOperationCompletes() throws {
        let queue = AudioProcessingQueue(
            label: "AudioProcessingQueueTests.synchronous-drain",
            qos: .userInitiated)
        let operationStarted = expectation(description: "operation starts")
        let releaseOperation = DispatchSemaphore(value: 0)
        let recorder = AudioProcessingQueueRecorder()

        queue.enqueue {
            operationStarted.fulfill()
            releaseOperation.wait()
            recorder.record(1, isOnQueue: queue.isExecutingOnCurrentQueue())
        }
        wait(for: [operationStarted], timeout: 2)

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            releaseOperation.signal()
        }
        queue.drain()

        XCTAssertEqual(recorder.values, [1])
        XCTAssertEqual(recorder.queueOwnership, [true])
    }
}

private final class AudioProcessingQueueRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [Int] = []
    private var storedQueueOwnership: [Bool] = []

    var values: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    var queueOwnership: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return storedQueueOwnership
    }

    func record(_ value: Int, isOnQueue: Bool) {
        lock.lock()
        storedValues.append(value)
        storedQueueOwnership.append(isOnQueue)
        lock.unlock()
    }
}
