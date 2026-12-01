import Foundation

enum SpeechRuntimeRetentionOutcome: Equatable, Sendable {
    case unloaded
    case notPrepared
    case deferUntilIdle
    case retry(String)
}

final class SpeechRuntimeRetentionCoordinator: @unchecked Sendable {
    typealias Sleep = @Sendable (UInt64) async throws -> Void
    typealias Attempt = @Sendable () -> SpeechRuntimeRetentionOutcome
    typealias RetryHandler = @Sendable (String) -> Void

    private let lock = NSLock()
    private let sleep: Sleep
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    init(sleep: @escaping Sleep) {
        self.sleep = sleep
    }

    func schedule(
        after timeout: TimeInterval?,
        attempt: @escaping Attempt,
        onRetry: @escaping RetryHandler,
        onScheduled: @escaping @Sendable (TimeInterval) -> Void
    ) {
        schedule(
            after: timeout,
            expectedGeneration: nil,
            attempt: attempt,
            onRetry: onRetry,
            onScheduled: onScheduled)
    }

    func cancel() {
        lock.lock()
        generation &+= 1
        let taskToCancel = task
        task = nil
        lock.unlock()
        taskToCancel?.cancel()
    }

    private func schedule(
        after timeout: TimeInterval?,
        expectedGeneration: UInt64?,
        attempt: @escaping Attempt,
        onRetry: @escaping RetryHandler,
        onScheduled: @escaping @Sendable (TimeInterval) -> Void
    ) {
        lock.lock()
        if let expectedGeneration, generation != expectedGeneration {
            lock.unlock()
            return
        }
        generation &+= 1
        let scheduledGeneration = generation
        let previousTask = task
        task = nil
        guard let timeout, timeout > 0 else {
            lock.unlock()
            previousTask?.cancel()
            return
        }
        task = Task { [sleep] in
            do {
                try await sleep(UInt64(timeout * 1_000_000_000))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let outcome = self.performIfCurrent(scheduledGeneration, attempt: attempt) else {
                return
            }
            switch outcome {
            case .unloaded, .notPrepared:
                return
            case .deferUntilIdle:
                self.schedule(
                    after: timeout,
                    expectedGeneration: scheduledGeneration,
                    attempt: attempt,
                    onRetry: onRetry,
                    onScheduled: onScheduled)
            case .retry(let message):
                onRetry(message)
                self.schedule(
                    after: timeout,
                    expectedGeneration: scheduledGeneration,
                    attempt: attempt,
                    onRetry: onRetry,
                    onScheduled: onScheduled)
            }
        }
        lock.unlock()
        previousTask?.cancel()
        onScheduled(timeout)
    }

    private func performIfCurrent(
        _ expectedGeneration: UInt64,
        attempt: Attempt
    ) -> SpeechRuntimeRetentionOutcome? {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return nil }
        task = nil
        return attempt()
    }
}
