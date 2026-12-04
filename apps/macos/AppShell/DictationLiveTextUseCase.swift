import AIProcessingCore
import DictationOrchestrationCore
import Foundation

/// Runs the per-partial live AI step against the immutable settings of the active session.
/// Session lookup and generation validation remain supplied by the runtime boundary.
internal final class DictationLiveTextUseCase: @unchecked Sendable {
    private let pipeline: LiveTextPipeline
    private let resilienceCoordinator: LiveAIResilienceCoordinator
    private let now: () -> Date
    private let isGenerationCurrent: (UInt64) -> Bool
    private let inputProvider: (UInt64) -> LiveTextProcessingInput?
    private let onMissingInput: () -> Void
    private let onOutcome: (AIProcessingOutcome) -> Void

    init(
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

    func process(_ request: LiveInsertionRequest) async -> LiveInsertionResult {
        let fallback = LiveInsertionResult(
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
        return LiveInsertionResult(
            generation: request.generation,
            sequence: request.sequence,
            text: outcome.text)
    }
}
