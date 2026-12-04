import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import SessionCore
import SnippetCore

struct DictationFinalTextRequest {
    let fallbackLocale: Locale
    let snippetMatcher: DefaultSnippetMatcher?
    let aiService: AIProcessingService
    let configuration: AIProcessingConfiguration
    let context: String?
    let dictionaryTerms: [String]
    let aiDisabledReason: String
}

struct DictationFinalTextResult {
    let transcript: String
    let languageCode: String
    let processingOutcome: AIProcessingOutcome
}

final class DictationFinalTextUseCase {
    private let sessionState: DictationSessionOwner
    private let textPipeline: any FinalTextProcessing

    init(sessionState: DictationSessionOwner, textPipeline: any FinalTextProcessing) {
        self.sessionState = sessionState
        self.textPipeline = textPipeline
    }

    func process(
        sessionID: UUID,
        transcript: FinalizedDictationTranscript,
        request: DictationFinalTextRequest
    ) async throws -> DictationFinalTextResult {
        try ensureFinalizing(sessionID: sessionID)
        let locale = resolvedLocale(
            languageCode: transcript.languageCode,
            fallback: request.fallbackLocale)
        let processing = await textPipeline.process(
            text: transcript.text,
            input: FinalTextPipelineInput(
                locale: locale,
                snippetMatcher: request.snippetMatcher,
                aiService: request.aiService,
                configuration: request.configuration,
                context: request.context,
                dictionaryTerms: request.dictionaryTerms,
                aiDisabledReason: request.aiDisabledReason))
        try ensureFinalizing(sessionID: sessionID)

        guard sessionState.handle(
            .finalSegment(sessionID: sessionID, text: processing.transcript),
            forSessionID: sessionID) == .applied else {
            throw DictationRuntimeError.sessionFinalizationInterrupted
        }

        return DictationFinalTextResult(
            transcript: processing.transcript,
            languageCode: transcript.languageCode,
            processingOutcome: processing.outcome)
    }

    private func ensureFinalizing(sessionID: UUID) throws {
        let snapshot = sessionState.snapshot()
        guard snapshot.sessionID == sessionID else { throw CancellationError() }
        if snapshot.state == .cancelled { throw CancellationError() }
        guard snapshot.state == .finalizing else {
            throw DictationRuntimeError.sessionFinalizationInterrupted
        }
    }

    private func resolvedLocale(languageCode: String, fallback: Locale) -> Locale {
        switch languageCode.lowercased() {
        case "de": Locale(identifier: "de_DE")
        case "en": Locale(identifier: "en_US")
        default: fallback
        }
    }
}
