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

    private enum AttemptAction {
        case stale
        case wait(Task<SpeechRuntimeRetentionOutcome, Never>)
        case run(Task<SpeechRuntimeRetentionOutcome, Never>)
    }

    private let lock = NSLock()
    private let sleep: Sleep
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?
    private var inFlightAttempt: Task<SpeechRuntimeRetentionOutcome, Never>?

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
        cancelScheduledWork()
    }

    func cancelAndWait() async {
        let taskToWaitFor = cancelScheduledWork()
        await taskToWaitFor?.value
    }

    @discardableResult
    private func cancelScheduledWork() -> Task<Void, Never>? {
        lock.lock()
        generation &+= 1
        let taskToCancel = task
        task = nil
        lock.unlock()
        taskToCancel?.cancel()
        return taskToCancel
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
                  let outcome = await self.performIfCurrent(scheduledGeneration, attempt: attempt) else {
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
            self.finishScheduledTask(generation: scheduledGeneration)
        }
        lock.unlock()
        previousTask?.cancel()
        onScheduled(timeout)
    }

    private func performIfCurrent(
        _ expectedGeneration: UInt64,
        attempt: @escaping Attempt
    ) async -> SpeechRuntimeRetentionOutcome? {
        while true {
            switch makeAttemptAction(expectedGeneration, attempt: attempt) {
            case .stale:
                return nil
            case .wait(let inFlightAttempt):
                _ = await inFlightAttempt.value
            case .run(let attemptTask):
                let outcome = await attemptTask.value
                return finishAttempt(outcome: outcome, generation: expectedGeneration)
            }
        }
    }

    private func makeAttemptAction(
        _ expectedGeneration: UInt64,
        attempt: @escaping Attempt
    ) -> AttemptAction {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return .stale }
        if let inFlightAttempt { return .wait(inFlightAttempt) }
        let attemptTask = Task.detached(priority: .utility) {
            await Task.yield()
            return attempt()
        }
        inFlightAttempt = attemptTask
        return .run(attemptTask)
    }

    private func finishAttempt(
        outcome: SpeechRuntimeRetentionOutcome,
        generation expectedGeneration: UInt64
    ) -> SpeechRuntimeRetentionOutcome? {
        lock.lock()
        defer { lock.unlock() }
        inFlightAttempt = nil
        return generation == expectedGeneration ? outcome : nil
    }

    private func finishScheduledTask(generation expectedGeneration: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return }
        task = nil
    }
}
