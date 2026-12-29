import Foundation

/// Owns the polling task used while streaming text has no available insertion target.
/// The task is bound to the session that requested it and cannot migrate to a later session.
final class PendingStreamingInsertionCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    @discardableResult
    func schedule(
        sessionID: UUID,
        pollNanoseconds: UInt64,
        shouldContinue: @escaping @Sendable (UUID) -> Bool,
        retry: @escaping @Sendable (UUID) async -> Void
    ) -> Bool {
        lock.lock()
        guard task == nil else {
            lock.unlock()
            return false
        }
        generation += 1
        let taskGeneration = generation
        let scheduledTask = Task { [weak self] in
            defer { self?.finish(generation: taskGeneration) }
            while !Task.isCancelled, shouldContinue(sessionID) {
                do {
                    try await Task.sleep(nanoseconds: pollNanoseconds)
                } catch is CancellationError {
                    return
                } catch {
                    return
                }
                guard !Task.isCancelled, shouldContinue(sessionID) else { return }
                await retry(sessionID)
            }
        }
        task = scheduledTask
        lock.unlock()
        return true
    }

    func cancel() {
        let taskToCancel = lock.withLock { () -> Task<Void, Never>? in
            generation += 1
            let currentTask = task
            task = nil
            return currentTask
        }
        taskToCancel?.cancel()
    }

    private func finish(generation taskGeneration: UInt64) {
        lock.withLock {
            guard generation == taskGeneration else { return }
            task = nil
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
