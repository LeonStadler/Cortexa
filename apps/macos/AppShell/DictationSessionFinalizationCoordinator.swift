import DictationOrchestrationCore
import Foundation

/// Fixed Live/Finalize stop pipeline operations, bound to the active runtime session.
struct DictationSessionFinalizationOperations {
    let drainAudioCapture: () async throws -> Void
    let finalizeAudio: (UUID) async throws -> FinalizedDictationTranscript
    let waitForLiveInsertion: () async -> Void
    let ensureSessionActive: (UUID) throws -> Void
    let makeFinalTextRequest: (UUID) throws -> DictationFinalTextRequest
    let processFinalText: (UUID, FinalizedDictationTranscript, DictationFinalTextRequest) async throws
        -> DictationFinalTextResult
}

/// Coordinates the fixed audio-finalization and final-text pipeline for one session.
final class DictationSessionFinalizationCoordinator {
    private let operations: DictationSessionFinalizationOperations

    init(operations: DictationSessionFinalizationOperations) {
        self.operations = operations
    }

    func finalize(sessionID: UUID) async throws -> DictationFinalTextResult {
        try await operations.drainAudioCapture()
        let finalizedTranscript = try await operations.finalizeAudio(sessionID)
        await operations.waitForLiveInsertion()
        try operations.ensureSessionActive(sessionID)
        let request = try operations.makeFinalTextRequest(sessionID)
        return try await operations.processFinalText(sessionID, finalizedTranscript, request)
    }
}
