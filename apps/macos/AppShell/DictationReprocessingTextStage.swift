import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import JobPersistence
import SnippetCore

struct DictationReprocessingTextResult {
    let transcript: String
    let outcome: AIProcessingOutcome
    let aiUnavailableReason: String?
}

struct DictationReprocessingTextStage {
    typealias AIServiceProvider = @Sendable () throws -> AIProcessingService

    private let finalTextProcessing: any FinalTextProcessing
    private let aiServiceProvider: AIServiceProvider

    init(
        finalTextProcessing: any FinalTextProcessing,
        aiServiceProvider: @escaping AIServiceProvider
    ) {
        self.finalTextProcessing = finalTextProcessing
        self.aiServiceProvider = aiServiceProvider
    }

    func process(
        text: String,
        configuration snapshot: DictationConfigurationSnapshot
    ) async throws -> DictationReprocessingTextResult {
        let aiSettings = try reprocessingAIConfiguration(snapshot)
        let aiService = try aiServiceProvider()
        let aiUnavailableReason = reprocessingAIUnavailableReason(
            snapshot: snapshot,
            configuration: aiSettings,
            service: aiService)
        let processed = await finalTextProcessing.process(
            text: text,
            input: FinalTextPipelineInput(
                locale: reprocessingLocale(snapshot.languageCode),
                snippetMatcher: DefaultSnippetMatcher(
                    rules: snapshot.snippetRules.map {
                        SnippetRule(
                            id: $0.id,
                            trigger: $0.trigger,
                            replacement: $0.replacement,
                            caseSensitive: $0.caseSensitive,
                            localeIdentifier: $0.localeIdentifier)
                    }),
                aiService: aiUnavailableReason == nil
                    ? aiService
                    : AIProcessingService(providers: []),
                configuration: aiSettings,
                context: nil,
                dictionaryTerms: snapshot.dictionaryTerms,
                aiDisabledReason: "Final AI processing is disabled in the saved attempt settings."))
        return DictationReprocessingTextResult(
            transcript: processed.transcript,
            outcome: processed.outcome,
            aiUnavailableReason: aiUnavailableReason)
    }

    private func reprocessingAIConfiguration(
        _ snapshot: DictationConfigurationSnapshot
    ) throws -> AIProcessingConfiguration {
        guard let revisionGoal = AIRevisionGoal(rawValue: snapshot.aiOptions.revisionGoal),
              let formattingMode = AIFormattingMode(rawValue: snapshot.aiOptions.formattingMode),
              let style = AIWritingStyle(rawValue: snapshot.aiOptions.writingStyle),
              let salutation = AISalutation(rawValue: snapshot.aiOptions.salutation) else {
            throw JobPersistenceError.invalidData("Der gespeicherte AI-Konfigurationssnapshot ist ungültig.")
        }
        return AIProcessingConfiguration(
            enabled: snapshot.aiOptions.enabled,
            selectedModelID: snapshot.aiModelID,
            applyDuringLiveInsertion: snapshot.aiOptions.applyDuringLiveInsertion,
            applyToFinalResult: snapshot.aiOptions.applyToFinalResult,
            revisionGoal: revisionGoal,
            formattingMode: formattingMode,
            style: style,
            salutation: salutation,
            cleanupEnabled: snapshot.aiOptions.cleanupEnabled,
            cleanupIntensity: snapshot.aiOptions.cleanupIntensity,
            toneAdjustmentEnabled: snapshot.aiOptions.toneAdjustmentEnabled,
            salutationAdjustmentEnabled: snapshot.aiOptions.salutationAdjustmentEnabled,
            formatAdaptationEnabled: snapshot.aiOptions.formatAdaptationEnabled)
    }

    private func reprocessingAIUnavailableReason(
        snapshot: DictationConfigurationSnapshot,
        configuration: AIProcessingConfiguration,
        service: AIProcessingService
    ) -> String? {
        guard configuration.enabled,
              configuration.applyToFinalResult,
              configuration.requiresAIModelInvocation else { return nil }
        guard let modelID = snapshot.aiModelID else {
            return "The saved AI selection is unavailable because this attempt has no selected model. Keeping the original text."
        }
        guard let providerID = snapshot.aiProviderID else {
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

    private func reprocessingLocale(_ languageCode: String) -> Locale {
        switch languageCode {
        case "de": return Locale(identifier: "de_DE")
        case "en": return Locale(identifier: "en_US")
        default: return Locale(identifier: languageCode)
        }
    }
}
