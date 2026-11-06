import AIProcessingCore
import Foundation
import SnippetCore

struct FinalTextPipelineResult {
    let transcript: String
    let outcome: AIProcessingOutcome
}

struct FinalTextPipeline {
    private let textProcessor = DictationTextProcessor()

    func process(
        text: String,
        locale: Locale,
        snippetMatcher: DefaultSnippetMatcher?,
        aiService: AIProcessingService,
        configuration: AIProcessingConfiguration,
        context: String?,
        dictionaryTerms: [String],
        aiDisabledReason: String
    ) async -> FinalTextPipelineResult {
        let normalized = textProcessor.sanitize(textProcessor.normalize(text), stage: .final)
        let snippetText = snippetMatcher?.applyToFinal(normalized, locale: locale) ?? normalized
        let outcome: AIProcessingOutcome
        if configuration.applyToFinalResult {
            outcome = await aiService.process(
                AIProcessingRequest(
                    text: snippetText,
                    stage: .final,
                    locale: locale,
                    configuration: configuration,
                    appContextText: context,
                    dictionaryTerms: dictionaryTerms))
        } else {
            outcome = .bypassed(text: snippetText, reason: aiDisabledReason)
        }
        return FinalTextPipelineResult(
            transcript: textProcessor.sanitize(outcome.text, stage: .final),
            outcome: outcome)
    }
}
