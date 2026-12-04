import AIProcessingCore
import ASRCore
import Foundation

public enum DictationReprocessingAttemptSource: Sendable {
    case savedASRCheckpoint(text: String, recognizedLanguageCode: String?)
    case confirmedAudio(url: URL, fallbackLanguageCode: String)
    case activeResult(text: String, languageCode: String)
}

public protocol DictationReprocessingAudioTranscribing: Sendable {
    func transcribe(audioURL: URL) async throws -> FinalTranscript
}

public protocol DictationReprocessingASRCheckpointSaving: Sendable {
    func saveASRCheckpoint(
        transcript: String,
        recognizedLanguageCode: String?
    ) async throws
}

public protocol DictationReprocessingTextProcessing {
    func process(text: String) async throws -> DictationReprocessingTextResult
}

public struct DictationReprocessingAttemptResult: Sendable {
    public let transcript: String
    public let languageCode: String?
    public let outcome: AIProcessingOutcome
    public let aiUnavailableReason: String?

    public init(
        transcript: String,
        languageCode: String?,
        outcome: AIProcessingOutcome,
        aiUnavailableReason: String?
    ) {
        self.transcript = transcript
        self.languageCode = languageCode
        self.outcome = outcome
        self.aiUnavailableReason = aiUnavailableReason
    }
}

public struct DictationReprocessingAttemptRunner {
    private let audioTranscriber: any DictationReprocessingAudioTranscribing
    private let checkpointStore: any DictationReprocessingASRCheckpointSaving
    private let textStage: any DictationReprocessingTextProcessing
    private let textProcessor = DictationTextProcessor()

    public init(
        audioTranscriber: any DictationReprocessingAudioTranscribing,
        checkpointStore: any DictationReprocessingASRCheckpointSaving,
        textStage: any DictationReprocessingTextProcessing
    ) {
        self.audioTranscriber = audioTranscriber
        self.checkpointStore = checkpointStore
        self.textStage = textStage
    }

    public func run(
        source: DictationReprocessingAttemptSource
    ) async throws -> DictationReprocessingAttemptResult {
        try Task.checkCancellation()

        let asrTranscript: String
        let languageCode: String?
        switch source {
        case .savedASRCheckpoint(let text, let recognizedLanguageCode):
            try await checkpointStore.saveASRCheckpoint(
                transcript: text,
                recognizedLanguageCode: recognizedLanguageCode)
            asrTranscript = textProcessor.normalize(text)
            languageCode = recognizedLanguageCode

        case .confirmedAudio(let url, let fallbackLanguageCode):
            let recognition = try await audioTranscriber.transcribe(audioURL: url)
            languageCode = recognition.language ?? fallbackLanguageCode
            try await checkpointStore.saveASRCheckpoint(
                transcript: recognition.text,
                recognizedLanguageCode: languageCode)
            asrTranscript = textProcessor.normalize(recognition.text)

        case .activeResult(let text, let activeLanguageCode):
            asrTranscript = textProcessor.normalize(text)
            languageCode = activeLanguageCode
        }

        try Task.checkCancellation()
        let processed = try await textStage.process(text: asrTranscript)
        try Task.checkCancellation()
        return DictationReprocessingAttemptResult(
            transcript: processed.transcript,
            languageCode: languageCode,
            outcome: processed.outcome,
            aiUnavailableReason: processed.aiUnavailableReason)
    }
}
