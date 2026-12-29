import AIProcessingCore
import Foundation
import SnippetCore

public struct DictationReprocessingTextInput: Sendable {
    public let locale: Locale
    public let snippetRules: [SnippetRule]
    public let dictionaryTerms: [String]
    public let aiConfiguration: AIProcessingConfiguration
    public let selectedProviderID: String?

    public init(
        locale: Locale,
        snippetRules: [SnippetRule],
        dictionaryTerms: [String],
        aiConfiguration: AIProcessingConfiguration,
        selectedProviderID: String?
    ) {
        self.locale = locale
        self.snippetRules = snippetRules
        self.dictionaryTerms = dictionaryTerms
        self.aiConfiguration = aiConfiguration
        self.selectedProviderID = selectedProviderID
    }
}

public struct DictationReprocessingTextResult: Sendable {
    public let transcript: String
    public let outcome: AIProcessingOutcome
    public let aiUnavailableReason: String?

    public init(
        transcript: String,
        outcome: AIProcessingOutcome,
        aiUnavailableReason: String?
    ) {
        self.transcript = transcript
        self.outcome = outcome
        self.aiUnavailableReason = aiUnavailableReason
    }
}

public struct DictationReprocessingTextUseCase {
    private let finalTextProcessing: any FinalTextProcessing

    public init(finalTextProcessing: any FinalTextProcessing) {
        self.finalTextProcessing = finalTextProcessing
    }

    public func process(
        text: String,
        input: DictationReprocessingTextInput,
        aiService: AIProcessingService
    ) async -> DictationReprocessingTextResult {
        let aiUnavailableReason = unavailableReason(input: input, service: aiService)
        let processed = await finalTextProcessing.process(
            text: text,
            input: FinalTextPipelineInput(
                locale: input.locale,
                snippetMatcher: DefaultSnippetMatcher(rules: input.snippetRules),
                aiService: aiUnavailableReason == nil
                    ? aiService
                    : AIProcessingService(providers: []),
                configuration: input.aiConfiguration,
                context: nil,
                dictionaryTerms: input.dictionaryTerms,
                aiDisabledReason: "Final AI processing is disabled in the saved attempt settings."))
        return DictationReprocessingTextResult(
            transcript: processed.transcript,
            outcome: processed.outcome,
            aiUnavailableReason: aiUnavailableReason)
    }

    private func unavailableReason(
        input: DictationReprocessingTextInput,
        service: AIProcessingService
    ) -> String? {
        let configuration = input.aiConfiguration
        guard configuration.enabled,
              configuration.applyToFinalResult,
              configuration.requiresAIModelInvocation else { return nil }
        guard let modelID = configuration.selectedModelID else {
            return "The saved AI selection is unavailable because this attempt has no selected model. Keeping the original text."
        }
        guard let providerID = input.selectedProviderID else {
            return "The saved AI selection is unavailable because this attempt has no provider identity. Keeping the original text."
        }
        guard let model = service.catalog().model(id: modelID) else {
            return "The saved AI model \(modelID) is not available in the configured provider catalog. Keeping the original text."
        }
        guard model.providerID == providerID else {
            return "The saved AI model \(modelID) belongs to provider \(model.providerID), but this attempt selected provider \(providerID). Keeping the original text."
        }
        guard model.availability.isAvailable else {
            let reason = model.availability.reason ?? "The saved AI model is currently unavailable."
            return "The saved AI model \(modelID) is unavailable: \(reason) Keeping the original text."
        }
        return nil
    }
}
