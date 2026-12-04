import AIProcessingCore
import Foundation

/// Owns cooldown and repeated-failure diagnostic policy for live AI processing.
public final class LiveAIResilienceCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var cooldownUntil: Date?
    private var lastFailureDiagnostic: (message: String, date: Date)?

    public init() {}

    public func shouldAttemptLiveProcessing(at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let cooldownUntil else { return true }
        return cooldownUntil <= now
    }

    public func recordLiveOutcome(_ outcome: AIProcessingOutcome, at now: Date) {
        guard case .failedFallback(_, _, let reason) = outcome,
              isTransientFailure(reason) else { return }
        lock.lock()
        defer { lock.unlock() }
        cooldownUntil = now.addingTimeInterval(8)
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

        resilienceCoordinator.recordLiveOutcome(outcome, at: now())
        onOutcome(outcome)
        return LiveTextProcessingResult(
            generation: request.generation,
            sequence: request.sequence,
            text: outcome.text)
    }
}
