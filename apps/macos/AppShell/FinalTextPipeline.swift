import AIProcessingCore
import Foundation
import SnippetCore

struct FinalTextPipelineResult {
    let transcript: String
    let outcome: AIProcessingOutcome
}

struct FinalTextPipelineInput {
    let locale: Locale
    let snippetMatcher: DefaultSnippetMatcher?
    let aiService: AIProcessingService
    let configuration: AIProcessingConfiguration
    let context: String?
    let dictionaryTerms: [String]
    let aiDisabledReason: String
}

protocol FinalTextProcessing {
    func process(text: String, input: FinalTextPipelineInput) async -> FinalTextPipelineResult
}

struct FinalTextPipeline {
    private let textProcessor = DictationTextProcessor()

    func process(text: String, input: FinalTextPipelineInput) async -> FinalTextPipelineResult {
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

extension FinalTextPipeline: FinalTextProcessing {}
