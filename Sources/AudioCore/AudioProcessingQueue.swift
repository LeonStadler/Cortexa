import Foundation

/// Owns the serial queue shared by capture processing and journal flush work.
public final class AudioProcessingQueue: @unchecked Sendable {
    public typealias Operation = @Sendable () -> Void

    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Bool>()

    public init(label: String, qos: DispatchQoS) {
        queue = DispatchQueue(label: label, qos: qos)
        queue.setSpecific(key: queueKey, value: true)
    }

    /// Wraps an existing serial queue for clients migrating from the DispatchQueue-based API.
    public init(wrapping queue: DispatchQueue) {
        self.queue = queue
        queue.setSpecific(key: queueKey, value: true)
    }

    public func enqueue(_ operation: @escaping Operation) {
        queue.async(execute: operation)
    }

    public func isExecutingOnCurrentQueue() -> Bool {
        DispatchQueue.getSpecific(key: queueKey) == true
    }

    /// Synchronously drains queued audio work. Call only after submissions stop and off this queue.
    public func drain() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {}
    }

    /// Asynchronously waits for all work enqueued before this call to complete.
    public func waitUntilIdle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enqueue { continuation.resume() }
        }
    }
}
