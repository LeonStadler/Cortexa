import AIProcessingCore
import Foundation
import SnippetCore

public struct DictationTextProcessor {
    public init() {}

    public func normalize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func sanitize(_ text: String, stage: AIProcessingStage) -> String {
        guard !text.isEmpty else { return "" }

        var cleaned = text
        let artifactPatterns = [
            #"\((?:music|musik|silence|stille|noise|rauschen|background noise|husten|cough|laughing|laughter|applause|beep)\)"#,
            #"\[(?:music|musik|silence|stille|noise|rauschen|background noise|husten|cough|laughing|laughter|applause|beep)\]"#,
            #"\*(?:music|musik|noise|rauschen|cough|husten|laughing|laughter)\*"#,
        ]

        for pattern in artifactPatterns {
            cleaned = cleaned.replacingOccurrences(
                of: pattern,
                with: "",
                options: [.regularExpression, .caseInsensitive])
        }

        cleaned = cleaned.replacingOccurrences(
            of: #"\s{2,}"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(
            of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        let lowered = cleaned.lowercased()
        let standaloneArtifacts: Set<String> = [
            "music", "musik", "silence", "stille", "background noise", "noise", "rauschen",
            "cough", "husten", "laughing", "laughter", "applause",
        ]

        if standaloneArtifacts.contains(lowered) {
            return ""
        }

        if stage == .live,
           cleaned.count <= 24,
           standaloneArtifacts.contains(
                lowered.replacingOccurrences(
                    of: "[^a-zA-ZäöüÄÖÜß ]",
                    with: "",
                    options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)) {
            return ""
        }

        return cleaned
    }
}

public struct FinalTextPipelineResult {
    public let transcript: String
    public let outcome: AIProcessingOutcome

    public init(transcript: String, outcome: AIProcessingOutcome) {
        self.transcript = transcript
        self.outcome = outcome
    }
}

public struct FinalTextPipelineInput {
    public let locale: Locale
    public let snippetMatcher: DefaultSnippetMatcher?
    public let aiService: AIProcessingService
    public let configuration: AIProcessingConfiguration
    public let context: String?
    public let dictionaryTerms: [String]
    public let aiDisabledReason: String

    public init(
        locale: Locale,
        snippetMatcher: DefaultSnippetMatcher?,
        aiService: AIProcessingService,
        configuration: AIProcessingConfiguration,
        context: String?,
        dictionaryTerms: [String],
        aiDisabledReason: String
    ) {
        self.locale = locale
        self.snippetMatcher = snippetMatcher
        self.aiService = aiService
        self.configuration = configuration
        self.context = context
        self.dictionaryTerms = dictionaryTerms
        self.aiDisabledReason = aiDisabledReason
    }
}

public protocol FinalTextProcessing {
    func process(text: String, input: FinalTextPipelineInput) async -> FinalTextPipelineResult
}

public struct FinalTextPipeline: FinalTextProcessing {
    private let textProcessor = DictationTextProcessor()

    public init() {}

    public func process(text: String, input: FinalTextPipelineInput) async -> FinalTextPipelineResult {
        let normalized = textProcessor.sanitize(textProcessor.normalize(text), stage: .final)
        let snippetText = input.snippetMatcher?.applyToFinal(normalized, locale: input.locale)
            ?? normalized
        let outcome: AIProcessingOutcome
        if input.configuration.applyToFinalResult {
            outcome = await input.aiService.process(
                AIProcessingRequest(
                    text: snippetText,
                    stage: .final,
                    locale: input.locale,
                    configuration: input.configuration,
                    appContextText: input.context,
                    dictionaryTerms: input.dictionaryTerms))
        } else {
            outcome = .bypassed(text: snippetText, reason: input.aiDisabledReason)
        }
        return FinalTextPipelineResult(
            transcript: textProcessor.sanitize(outcome.text, stage: .final),
            outcome: outcome)
    }
}
