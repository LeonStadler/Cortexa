import Foundation
import XCTest
@testable import AppShellSupport

final class SynchronizedLazyValueTests: XCTestCase {
    func testConcurrentFirstAccessCreatesAndSharesExactlyOneValue() {
        let value = SynchronizedLazyValue<LazyTestValue>()
        let counter = LockedLazyInitializationCounter()
        let identifiers = LockedLazyValueIdentifiers()

        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            let instance = value.value {
                counter.increment()
                Thread.sleep(forTimeInterval: 0.002)
                return LazyTestValue()
            }
            identifiers.insert(ObjectIdentifier(instance))
        }

        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(identifiers.values.count, 1)
    }
}

private final class LazyTestValue: @unchecked Sendable {}

private final class LockedLazyInitializationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCount = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCount
    }

    func increment() {
        lock.lock()
        storedCount += 1
        lock.unlock()
    }
}

private final class LockedLazyValueIdentifiers: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: Set<ObjectIdentifier> = []

    var values: Set<ObjectIdentifier> {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    func insert(_ identifier: ObjectIdentifier) {
        lock.lock()
        storedValues.insert(identifier)
        lock.unlock()
    }
}
