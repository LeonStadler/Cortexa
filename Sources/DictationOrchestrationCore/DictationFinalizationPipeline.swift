import Foundation

public struct FinalizedDictationTranscript: Sendable, Equatable {
    public let text: String
    public let languageCode: String

    public init(text: String, languageCode: String) {
        self.text = text
        self.languageCode = languageCode
    }
}

public struct DictationSessionFinalizationOperations {
    public let drainAudioCapture: () async throws -> Void
    public let finalizeAudio: (UUID) async throws -> FinalizedDictationTranscript
    public let waitForLiveInsertion: () async -> Void
    public let ensureSessionActive: (UUID) throws -> Void
    public let makeFinalTextRequest: (UUID) throws -> DictationFinalTextRequest
    public let processFinalText: (UUID, FinalizedDictationTranscript, DictationFinalTextRequest) async throws
        -> DictationFinalTextResult

    public init(
        drainAudioCapture: @escaping () async throws -> Void,
        finalizeAudio: @escaping (UUID) async throws -> FinalizedDictationTranscript,
        waitForLiveInsertion: @escaping () async -> Void,
        ensureSessionActive: @escaping (UUID) throws -> Void,
        makeFinalTextRequest: @escaping (UUID) throws -> DictationFinalTextRequest,
        processFinalText: @escaping (UUID, FinalizedDictationTranscript, DictationFinalTextRequest) async throws
            -> DictationFinalTextResult
    ) {
        self.drainAudioCapture = drainAudioCapture
        self.finalizeAudio = finalizeAudio
        self.waitForLiveInsertion = waitForLiveInsertion
        self.ensureSessionActive = ensureSessionActive
        self.makeFinalTextRequest = makeFinalTextRequest
        self.processFinalText = processFinalText
    }
}

/// Owns the fixed audio-finalization and final-text sequence for one dictation session.
public struct DictationSessionFinalizationCoordinator {
    private let operations: DictationSessionFinalizationOperations

    public init(operations: DictationSessionFinalizationOperations) {
        self.operations = operations
    }

    public func finalize(sessionID: UUID) async throws -> DictationFinalTextResult {
        try await operations.drainAudioCapture()
        let finalizedTranscript = try await operations.finalizeAudio(sessionID)
        await operations.waitForLiveInsertion()
        try operations.ensureSessionActive(sessionID)
        let request = try operations.makeFinalTextRequest(sessionID)
        return try await operations.processFinalText(sessionID, finalizedTranscript, request)
    }
}
