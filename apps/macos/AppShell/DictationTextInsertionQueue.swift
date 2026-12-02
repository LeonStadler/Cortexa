import Foundation

/// Owns the serial queue shared by live partials, AI patches, and target retries.
final class DictationTextInsertionQueue: @unchecked Sendable {
    typealias Operation = @Sendable () -> Void

    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Bool>()

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        queue.setSpecific(key: queueKey, value: true)
    }

    func enqueue(_ operation: @escaping Operation) {
        queue.async(execute: operation)
    }

    func isExecutingOnCurrentQueue() -> Bool {
        DispatchQueue.getSpecific(key: queueKey) == true
    }

    func waitUntilIdle() async {
        guard !isExecutingOnCurrentQueue() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enqueue { continuation.resume() }
        }
    }
}
