import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import JobPersistence
import SnippetCore

struct DictationReprocessingTextStage {
    typealias AIServiceProvider = @Sendable () throws -> AIProcessingService

    private let useCase: DictationReprocessingTextUseCase
    private let aiServiceProvider: AIServiceProvider

    init(
        finalTextProcessing: any FinalTextProcessing,
        aiServiceProvider: @escaping AIServiceProvider
    ) {
        self.useCase = DictationReprocessingTextUseCase(finalTextProcessing: finalTextProcessing)
        self.aiServiceProvider = aiServiceProvider
    }

    func process(
        text: String,
        configuration snapshot: DictationConfigurationSnapshot
    ) async throws -> DictationReprocessingTextResult {
        let input = try makeTextInput(from: snapshot)
        let aiService = try aiServiceProvider()
        return await useCase.process(text: text, input: input, aiService: aiService)
    }

    private func makeTextInput(
        from snapshot: DictationConfigurationSnapshot
    ) throws -> DictationReprocessingTextInput {
        guard let revisionGoal = AIRevisionGoal(rawValue: snapshot.aiOptions.revisionGoal),
              let formattingMode = AIFormattingMode(rawValue: snapshot.aiOptions.formattingMode),
              let style = AIWritingStyle(rawValue: snapshot.aiOptions.writingStyle),
              let salutation = AISalutation(rawValue: snapshot.aiOptions.salutation) else {
            throw JobPersistenceError.invalidData("Der gespeicherte AI-Konfigurationssnapshot ist ungültig.")
        }
        let configuration = AIProcessingConfiguration(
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

        return DictationReprocessingTextInput(
            locale: reprocessingLocale(snapshot.languageCode),
            snippetRules: snapshot.snippetRules.map {
                SnippetRule(
                    id: $0.id,
                    trigger: $0.trigger,
                    replacement: $0.replacement,
                    caseSensitive: $0.caseSensitive,
                    localeIdentifier: $0.localeIdentifier)
            },
            dictionaryTerms: snapshot.dictionaryTerms,
            aiConfiguration: configuration,
            selectedProviderID: snapshot.aiProviderID)
    }

    private func reprocessingLocale(_ languageCode: String) -> Locale {
        switch languageCode {
        case "de": return Locale(identifier: "de_DE")
        case "en": return Locale(identifier: "en_US")
        default: return Locale(identifier: languageCode)
        }
    }
}
