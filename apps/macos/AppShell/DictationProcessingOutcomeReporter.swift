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
        case .livePaused:
            if let message = outcome.diagnosticMessage {
                publishDiagnostic(message)
            }
        case .failedFallback, .retryableFallback, .nonRetryableFallback, .httpFailure:
            let message = Self.safeFailureMessage(outcome: outcome)
            if stage == .live {
                guard liveAIResilienceCoordinator
                    .shouldEmitLiveFailureDiagnostic(message: message, at: now())
                else { return }
            }
            publishDiagnostic(message)
        default:
            break
        }
    }

    private static func safeFailureMessage(outcome: AIProcessingOutcome) -> String {
        switch outcome {
        case .httpFailure(_, _, let status):
            return "AI processing failed (HTTP \(status)). Original text retained."
        case .retryableFallback:
            return "AI processing temporarily unavailable. Original text retained; retry is possible."
        case .nonRetryableFallback:
            return "AI processing requires a configuration change. Original text retained."
        default:
            return "AI processing failed. Original text retained."
        }
    }
}
