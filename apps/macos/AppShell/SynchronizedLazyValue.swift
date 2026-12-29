import Foundation

/// Stores exactly one lazily created service even when concurrent callers arrive first.
/// The factory runs while the cell is locked and must not recursively request this same cell.
final class SynchronizedLazyValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value?

    func value(orCreate makeValue: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let storedValue { return storedValue }
        let value = makeValue()
        storedValue = value
        return value
    }
}
