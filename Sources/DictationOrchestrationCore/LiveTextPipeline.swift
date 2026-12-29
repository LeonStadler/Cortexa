import AIProcessingCore
import Foundation

public struct LiveTextProcessingInput: Sendable {
    public let locale: Locale
    public let aiService: AIProcessingService
    public let configuration: AIProcessingConfiguration
    public let context: String?
    public let dictionaryTerms: [String]

    public init(
        locale: Locale,
        aiService: AIProcessingService,
        configuration: AIProcessingConfiguration,
        context: String?,
        dictionaryTerms: [String]
    ) {
        self.locale = locale
        self.aiService = aiService
        self.configuration = configuration
        self.context = context
        self.dictionaryTerms = dictionaryTerms
    }
}

public struct LiveTextPipeline {
    public init() {}

    public func process(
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
