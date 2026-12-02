import ASRCore
import Foundation

struct DictationASREventOperations: Sendable {
    let currentSessionID: @Sendable () -> UUID?
    let handlePartial: @Sendable (PartialTranscript, UUID) -> Void
    let abortSession: @Sendable (String, UUID) async -> Void
    let publishDiagnostic: @Sendable (String) -> Void
}

/// Routes ASR adapter events into the current session's existing runtime actions.
struct DictationASREventCoordinator: Sendable {
    private let operations: DictationASREventOperations

    init(operations: DictationASREventOperations) {
        self.operations = operations
    }

    func handle(_ event: SpeechRecognitionRuntimeEvent) {
        switch event {
        case let .partial(sessionID, partial):
            guard operations.currentSessionID() == sessionID else { return }
            operations.handlePartial(partial, sessionID)
        case let .failure(sessionID, error):
            Task {
                await operations.abortSession(
                    "Live transcription failed: \(error.localizedDescription)",
                    sessionID)
            }
        case let .diagnostic(_, diagnostic):
            operations.publishDiagnostic(diagnostic)
        }
    }
}
