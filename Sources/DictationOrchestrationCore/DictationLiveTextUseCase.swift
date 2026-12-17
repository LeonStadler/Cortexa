import AIProcessingCore
import Foundation

/// Owns cooldown and repeated-failure diagnostic policy for live AI processing.
public final class LiveAIResilienceCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var cooldownUntil: Date?
    private var transientFailuresSinceSuccess = 0
    private var suspendedForSession = false
    private var lastFailureDiagnostic: (message: String, date: Date)?

    public init() {}

    public func shouldAttemptLiveProcessing(at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !suspendedForSession else { return false }
        guard let cooldownUntil else { return true }
        return cooldownUntil <= now
    }

    /// Returns true only when the transient retry budget is exhausted for this session.
    @discardableResult
    public func recordLiveOutcome(_ outcome: AIProcessingOutcome, at now: Date) -> Bool {
        let isTransient: Bool
        switch outcome {
        case .retryableFallback: isTransient = true
        case .httpFailure: isTransient = outcome.isRetryableHTTPFailure
        case .failedFallback(_, _, let reason): isTransient = isTransientFailure(reason)
        default: isTransient = false
        }
        lock.lock()
        defer { lock.unlock() }
        if outcome.requiresConfigurationChange {
            suspendedForSession = true
            return false
        }
        if case .processed = outcome {
            transientFailuresSinceSuccess = 0
            cooldownUntil = nil
            return false
        }
        guard isTransient else { return false }
        transientFailuresSinceSuccess += 1
        if transientFailuresSinceSuccess >= 3 {
            suspendedForSession = true
            return true
        }
        cooldownUntil = now.addingTimeInterval(8)
        return false
    }

    public func shouldEmitLiveFailureDiagnostic(message: String, at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let lastFailureDiagnostic,
           now.timeIntervalSince(lastFailureDiagnostic.date) < 12,
           lastFailureDiagnostic.message == message {
            return false
        }
        lastFailureDiagnostic = (message, now)
        return true
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        cooldownUntil = nil
        transientFailuresSinceSuccess = 0
        suspendedForSession = false
        lastFailureDiagnostic = nil
    }

    private func isTransientFailure(_ reason: String) -> Bool {
        let lowered = reason.lowercased()
        return lowered.contains("verbindung zum server konnte nicht hergestellt werden")
            || lowered.contains("connection")
            || lowered.contains("timed out")
            || lowered.contains("timeout")
            || lowered.contains("network")
    }
}

public struct LiveTextProcessingResult: Equatable, Sendable {
    public let generation: UInt64
    public let sequence: UInt64
    public let text: String

    public init(generation: UInt64, sequence: UInt64, text: String) {
        self.generation = generation
        self.sequence = sequence
        self.text = text
    }
}

/// Applies the live-AI step while preserving raw text on stale generations or unavailable input.
public final class DictationLiveTextUseCase: @unchecked Sendable {
    private let pipeline: LiveTextPipeline
    private let resilienceCoordinator: LiveAIResilienceCoordinator
    private let now: () -> Date
    private let isGenerationCurrent: (UInt64) -> Bool
    private let inputProvider: (UInt64) -> LiveTextProcessingInput?
    private let onMissingInput: () -> Void
    private let onOutcome: (AIProcessingOutcome) -> Void

    public init(
        pipeline: LiveTextPipeline,
        resilienceCoordinator: LiveAIResilienceCoordinator,
        now: @escaping () -> Date,
        isGenerationCurrent: @escaping (UInt64) -> Bool,
        inputProvider: @escaping (UInt64) -> LiveTextProcessingInput?,
        onMissingInput: @escaping () -> Void,
        onOutcome: @escaping (AIProcessingOutcome) -> Void
    ) {
        self.pipeline = pipeline
        self.resilienceCoordinator = resilienceCoordinator
        self.now = now
        self.isGenerationCurrent = isGenerationCurrent
        self.inputProvider = inputProvider
        self.onMissingInput = onMissingInput
        self.onOutcome = onOutcome
    }

    public func process(_ request: LiveInsertionRequest) async -> LiveTextProcessingResult {
        let fallback = LiveTextProcessingResult(
            generation: request.generation,
            sequence: request.sequence,
            text: request.text)
        guard isGenerationCurrent(request.generation),
              resilienceCoordinator.shouldAttemptLiveProcessing(at: now())
        else {
            return fallback
        }

        guard let input = inputProvider(request.generation) else {
            if isGenerationCurrent(request.generation) {
                onMissingInput()
            }
            return fallback
        }

        let outcome = await pipeline.process(text: request.text, input: input)
        guard isGenerationCurrent(request.generation) else { return fallback }

        let retriesExhausted = resilienceCoordinator.recordLiveOutcome(outcome, at: now())
        onOutcome(outcome)
        if retriesExhausted {
            onOutcome(.livePaused(text: request.text, reason: .repeatedTemporaryFailures))
        }
        if outcome.requiresConfigurationChange {
            onOutcome(.livePaused(text: request.text, reason: .configurationRequired))
        }
        return LiveTextProcessingResult(
            generation: request.generation,
            sequence: request.sequence,
            text: outcome.text)
    }
}
