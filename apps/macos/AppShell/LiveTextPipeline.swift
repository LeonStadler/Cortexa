import AIProcessingCore
import Foundation

struct LiveTextPipeline {
    func process(
        text: String,
        locale: Locale,
        aiService: AIProcessingService,
        configuration: AIProcessingConfiguration,
        context: String?,
        dictionaryTerms: [String]
    ) async -> AIProcessingOutcome {
        await aiService.process(
            AIProcessingRequest(
                text: text,
                stage: .live,
                locale: locale,
                configuration: configuration,
                appContextText: context,
                dictionaryTerms: dictionaryTerms))
    }
}
