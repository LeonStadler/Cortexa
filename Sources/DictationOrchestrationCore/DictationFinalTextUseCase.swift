import AIProcessingCore
import Foundation
import SnippetCore

public struct DictationFinalTextRequest {
    public let fallbackLocale: Locale
    public let snippetMatcher: DefaultSnippetMatcher?
    public let aiService: AIProcessingService
    public let configuration: AIProcessingConfiguration
    public let context: String?
    public let dictionaryTerms: [String]
    public let aiDisabledReason: String

    public init(
        fallbackLocale: Locale,
        snippetMatcher: DefaultSnippetMatcher?,
        aiService: AIProcessingService,
        configuration: AIProcessingConfiguration,
        context: String?,
        dictionaryTerms: [String],
        aiDisabledReason: String
    ) {
        self.fallbackLocale = fallbackLocale
        self.snippetMatcher = snippetMatcher
        self.aiService = aiService
        self.configuration = configuration
        self.context = context
        self.dictionaryTerms = dictionaryTerms
        self.aiDisabledReason = aiDisabledReason
    }
}

public struct DictationFinalTextResult {
    public let transcript: String
    public let languageCode: String
    public let processingOutcome: AIProcessingOutcome

    public init(transcript: String, languageCode: String, processingOutcome: AIProcessingOutcome) {
        self.transcript = transcript
        self.languageCode = languageCode
        self.processingOutcome = processingOutcome
    }
}

public enum DictationFinalizationSessionStatus: Sendable {
    case finalizing
    case cancelled
    case unavailable
}

public protocol DictationFinalizationSession: Sendable {
    func status(sessionID: UUID) -> DictationFinalizationSessionStatus
    func applyFinalText(_ text: String, sessionID: UUID) -> Bool
}

public enum DictationFinalTextUseCaseError: Error, LocalizedError {
    case sessionFinalizationInterrupted

    public var errorDescription: String? {
        "Die Diktatfinalisierung wurde beendet, weil sich der Sessionzustand geändert hat."
    }
}

public struct DictationFinalTextUseCase {
    private let session: any DictationFinalizationSession
    private let textPipeline: any FinalTextProcessing

    public init(session: any DictationFinalizationSession, textPipeline: any FinalTextProcessing) {
        self.session = session
        self.textPipeline = textPipeline
    }

    public func process(
        sessionID: UUID,
        transcript: String,
        languageCode: String,
        request: DictationFinalTextRequest
    ) async throws -> DictationFinalTextResult {
        try ensureFinalizing(sessionID: sessionID)
        let locale = resolvedLocale(languageCode: languageCode, fallback: request.fallbackLocale)
        let processing = await textPipeline.process(
            text: transcript,
            input: FinalTextPipelineInput(
                locale: locale,
                snippetMatcher: request.snippetMatcher,
                aiService: request.aiService,
                configuration: request.configuration,
                context: request.context,
                dictionaryTerms: request.dictionaryTerms,
                aiDisabledReason: request.aiDisabledReason))
        try ensureFinalizing(sessionID: sessionID)

        guard session.applyFinalText(processing.transcript, sessionID: sessionID) else {
            throw DictationFinalTextUseCaseError.sessionFinalizationInterrupted
        }

        return DictationFinalTextResult(
            transcript: processing.transcript,
            languageCode: languageCode,
            processingOutcome: processing.outcome)
    }

    private func ensureFinalizing(sessionID: UUID) throws {
        switch session.status(sessionID: sessionID) {
        case .finalizing:
            return
        case .cancelled:
            throw CancellationError()
        case .unavailable:
            throw DictationFinalTextUseCaseError.sessionFinalizationInterrupted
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
