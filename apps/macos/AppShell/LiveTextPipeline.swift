import AIProcessingCore
import Foundation

struct LiveTextProcessingInput: Sendable {
    let locale: Locale
    let aiService: AIProcessingService
    let configuration: AIProcessingConfiguration
    let context: String?
    let dictionaryTerms: [String]
}

struct LiveTextPipeline {
    func process(
        text: String,
        input: LiveTextProcessingInput
    ) async -> AIProcessingOutcome {
        await input.aiService.process(
            AIProcessingRequest(
                text: text,
                stage: .live,
                locale: input.locale,
                configuration: input.configuration,
                appContextText: input.context,
                dictionaryTerms: input.dictionaryTerms))
    }
}
