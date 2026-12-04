import AIProcessingCore
import DictationOrchestrationCore
import Foundation

/// Applies the existing stage-specific policy for AI outcome diagnostics.
struct DictationProcessingOutcomeReporter: Sendable {
    private let liveAIResilienceCoordinator: LiveAIResilienceCoordinator
    private let now: @Sendable () -> Date
    private let publishDiagnostic: @Sendable (String) -> Void

    init(
        liveAIResilienceCoordinator: LiveAIResilienceCoordinator,
        now: @escaping @Sendable () -> Date,
        publishDiagnostic: @escaping @Sendable (String) -> Void
    ) {
        self.liveAIResilienceCoordinator = liveAIResilienceCoordinator
        self.now = now
        self.publishDiagnostic = publishDiagnostic
    }

    func report(_ outcome: AIProcessingOutcome, stage: AIProcessingStage) {
        switch outcome {
        case .processed where stage == .final:
            if let message = outcome.diagnosticMessage {
                publishDiagnostic(message)
            }
        case .failedFallback:
            if let message = outcome.diagnosticMessage {
                if stage == .live {
                    guard liveAIResilienceCoordinator
                        .shouldEmitLiveFailureDiagnostic(message: message, at: now())
                    else { return }
                }
                publishDiagnostic(message)
            }
        default:
            break
        }
    }
}
