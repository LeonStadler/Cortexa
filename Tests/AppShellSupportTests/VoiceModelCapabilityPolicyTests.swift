#if canImport(XCTest)
import ASRCore
import XCTest
@testable import AppShellSupport

final class VoiceModelCapabilityPolicyTests: XCTestCase {
    private let policy = VoiceModelCapabilityPolicy()
    private let models = LocalVoiceModelCatalog.availableModels(includeParakeet: true)

    func testEnglishNanoPrefersMultilingualNanoForGermanAndAuto() {
        let englishNano = model("whisper.nano.en")
        for language in [DictationLanguage.german, .auto] {
            let suggestion = policy.suggestedModel(
                for: .language(language), currentModel: englishNano,
                currentLanguage: .english, catalog: models, installedFiles: []
            )
            XCTAssertEqual(suggestion?.id, "whisper.nano")
        }
    }

    func testParakeetOffersInstalledCompatibleModelForFixedLanguageAndFeatures() {
        let parakeet = model("parakeet.multilingual")
        let standard = model("whisper.standard")
        let files: Set<String> = [standard.localFileName!]
        XCTAssertTrue(policy.supports(.language(.german), model: parakeet, currentLanguage: .auto))
        let choices: [VoiceModelCapabilityChoice] = [
            .translation(.english), .liveText, .quality(.accurate)
        ]
        for choice in choices {
            XCTAssertFalse(policy.supports(choice, model: parakeet, currentLanguage: .auto))
            XCTAssertEqual(policy.suggestedModel(
                for: choice, currentModel: parakeet, currentLanguage: .auto,
                catalog: models, installedFiles: files)?.id, standard.id)
        }
    }

    func testSuggestedFeatureModelAlsoSupportsCurrentLanguage() {
        let parakeet = model("parakeet.multilingual")
        let englishNano = model("whisper.nano.en")
        let standard = model("whisper.standard")
        let files: Set<String> = [englishNano.localFileName!, standard.localFileName!]
        XCTAssertEqual(policy.suggestedModel(
            for: .liveText, currentModel: parakeet, currentLanguage: .auto,
            catalog: models, installedFiles: files)?.id, standard.id)
    }

    func testPreservingSuggestionsKeepEveryCurrentCapabilityAndPreferInstalledModels() {
        let current = model("whisper.nano.en")
        let standard = model("whisper.standard")
        let choices: [VoiceModelCapabilityChoice] = [
            .translation(.english), .liveText, .quality(.accurate),
        ]

        let suggestions = policy.suggestedModels(
            preserving: choices, currentModel: current, currentLanguage: .english,
            catalog: models, installedFiles: [standard.localFileName!]
        )

        XCTAssertEqual(suggestions.first?.id, standard.id)
        XCTAssertTrue(suggestions.allSatisfy { candidate in
            choices.allSatisfy { policy.supports($0, model: candidate, currentLanguage: .english) }
        })
    }

    func testLanguageSuggestionSupportsBothCurrentAndRequestedLanguage() {
        let englishNano = model("whisper.nano.en")
        let standard = model("whisper.standard")
        let germanOnly = VoiceModelDescriptor(
            id: "german-only", providerID: VoiceProviderID.whisperCpp.rawValue,
            displayName: "German only", languageCode: "de", languageScope: .multilingual,
            supportsTranslationToEnglish: false,
            supportsAutomaticLanguageDetection: false,
            speedScore: 9, accuracyScore: 3, sizeLabel: "S",
            installState: .downloadable, localFileName: "german-only.bin"
        )
        XCTAssertEqual(policy.suggestedModel(
            for: .language(.german), currentModel: englishNano,
            currentLanguage: .english, catalog: [englishNano, germanOnly, standard],
            installedFiles: ["german-only.bin"])?.id, standard.id)
    }

    func testLanguageSuggestionsPrioritizeRequestedLanguageOverCurrentLanguage() {
        let englishNano = model("whisper.nano.en")
        let germanModel = VoiceModelDescriptor(
            id: "german-only", providerID: VoiceProviderID.whisperCpp.rawValue,
            displayName: "German only", languageCode: "de", languageScope: .multilingual,
            supportsTranslationToEnglish: false,
            supportsAutomaticLanguageDetection: false,
            speedScore: 9, accuracyScore: 3, sizeLabel: "S",
            installState: .downloadable, localFileName: "german-only.bin"
        )

        let suggestions = policy.suggestedModels(
            for: .language(.german), currentModel: englishNano,
            currentLanguage: .german, catalog: [englishNano, germanModel],
            installedFiles: ["german-only.bin"]
        )

        XCTAssertEqual(suggestions.map(\.id), [germanModel.id])
    }

    func testAutoQualityProfileIsSupportedWithoutQualityProfiles() {
        let parakeet = model("parakeet.multilingual")

        XCTAssertTrue(policy.supports(.quality(.auto), model: parakeet, currentLanguage: .auto))
        XCTAssertFalse(policy.supports(.quality(.accurate), model: parakeet, currentLanguage: .auto))
    }

    func testIncompatibleActiveChoicesOmitCapabilitiesThatAreDisabled() {
        let parakeet = model("parakeet.multilingual")

        let choices = policy.incompatibleActiveChoices(
            model: parakeet,
            proposedLanguage: .auto,
            translationOutput: .original,
            streamingEnabled: false,
            performanceProfile: .auto)

        XCTAssertTrue(choices.isEmpty)
    }

    func testIncompatibleActiveChoicesAreEmptyWhenModelSupportsEveryActiveCapability() {
        let standard = model("whisper.standard")

        let choices = policy.incompatibleActiveChoices(
            model: standard,
            proposedLanguage: .german,
            translationOutput: .english,
            streamingEnabled: true,
            performanceProfile: .accurate)

        XCTAssertTrue(choices.isEmpty)
    }

    func testIncompatibleActiveChoicesPreserveLanguageAndFeatureOrder() {
        let parakeet = model("parakeet.multilingual")

        let choices = policy.incompatibleActiveChoices(
            model: parakeet,
            proposedLanguage: .turkish,
            translationOutput: .english,
            streamingEnabled: true,
            performanceProfile: .accurate)

        XCTAssertEqual(choices, [
            .language(.turkish),
            .translation(.english),
            .liveText,
            .quality(.accurate)
        ])
    }

    func testIncompatibleActiveChoicesUseProposedLanguageAndOnlyActiveFeatures() {
        let parakeet = model("parakeet.multilingual")

        let choices = policy.incompatibleActiveChoices(
            model: parakeet,
            proposedLanguage: .auto,
            translationOutput: .english,
            streamingEnabled: false,
            performanceProfile: .auto)

        XCTAssertEqual(choices, [.translation(.english)])
    }

    func testActiveCapabilitySuggestionsKeepModelsWhenOptionalFeaturesAreDisabled() {
        let standard = model("whisper.standard")
        let parakeet = model("parakeet.multilingual")

        let suggestions = policy.suggestedModelsPreservingActiveCapabilities(
            currentModel: standard,
            currentLanguage: .auto,
            translationOutput: .original,
            streamingEnabled: false,
            performanceProfile: .auto,
            catalog: [standard, parakeet],
            selectableInstalledModelIDs: [],
            installedFiles: [])

        XCTAssertEqual(suggestions.map(\.id), [parakeet.id])
    }

    func testActiveCapabilitySuggestionsPreferInstalledModelsWhenAvailable() {
        let current = model("whisper.nano.en")
        let installed = model("whisper.standard")
        let downloadable = model("whisper.nano")

        let suggestions = policy.suggestedModelsPreservingActiveCapabilities(
            currentModel: current,
            currentLanguage: .english,
            translationOutput: .original,
            streamingEnabled: false,
            performanceProfile: .auto,
            catalog: [current, downloadable, installed],
            selectableInstalledModelIDs: [installed.id],
            installedFiles: [installed.localFileName!])

        XCTAssertEqual(suggestions.map(\.id), [installed.id])
    }

    func testActiveCapabilitySuggestionsKeepDownloadableModelsWhenNoneAreInstalled() {
        let current = model("whisper.nano.en")
        let standard = model("whisper.standard")
        let multilingualNano = model("whisper.nano")

        let suggestions = policy.suggestedModelsPreservingActiveCapabilities(
            currentModel: current,
            currentLanguage: .english,
            translationOutput: .original,
            streamingEnabled: false,
            performanceProfile: .auto,
            catalog: [current, standard, multilingualNano],
            selectableInstalledModelIDs: [],
            installedFiles: [])

        XCTAssertEqual(Set(suggestions.map(\.id)), Set([standard.id, multilingualNano.id]))
    }

    func testActiveCapabilitySuggestionsDoNotPreferBusyFilesAsInstalledModels() {
        let current = model("whisper.nano.en")
        let standard = model("whisper.standard")
        let multilingualNano = model("whisper.nano")

        let suggestions = policy.suggestedModelsPreservingActiveCapabilities(
            currentModel: current,
            currentLanguage: .english,
            translationOutput: .original,
            streamingEnabled: false,
            performanceProfile: .auto,
            catalog: [current, standard, multilingualNano],
            selectableInstalledModelIDs: [],
            installedFiles: [standard.localFileName!])

        XCTAssertEqual(Set(suggestions.map(\.id)), Set([standard.id, multilingualNano.id]))
    }

    func testSupportedLanguagesFollowDescriptorCapabilities() {
        let parakeet = model("parakeet.multilingual")

        XCTAssertEqual(
            Set(policy.supportedLanguages(for: parakeet)),
            Set([
                .auto, .german, .english, .french, .spanish, .italian, .dutch,
                .portuguese, .polish, .czech,
            ])
        )
        XCTAssertEqual(
            Set(policy.supportedLanguages(for: model("whisper.standard"))),
            Set(DictationLanguage.allCases)
        )
        XCTAssertEqual(policy.suggestedLanguage(for: model("whisper.nano.en"), currentLanguage: .german), .english)
    }

    func testParakeetLanguageSupportUsesCataloguedCodesWithoutLanguageSelection() {
        let parakeet = model("parakeet.multilingual")
        let installedFiles = Set([parakeet.localFileName!])

        XCTAssertTrue(policy.supports(language: .german, model: parakeet))
        XCTAssertFalse(policy.supports(language: .turkish, model: parakeet))
        XCTAssertEqual(
            policy.effectiveModel(
                for: .german,
                selectedModelID: parakeet.id,
                overrides: [],
                catalog: models,
                installedFiles: installedFiles)?.id,
            parakeet.id
        )
    }

    func testAutomaticResolutionNeverSelectsAnUndownloadedModel() {
        let parakeet = model("parakeet.multilingual")
        let standard = model("whisper.standard")

        XCTAssertNil(policy.bestInstalledSuggestion(
            for: .liveText, currentModel: parakeet, currentLanguage: .auto,
            catalog: [parakeet, standard], installedFiles: []
        ))
        XCTAssertEqual(policy.bestInstalledSuggestion(
            for: .liveText, currentModel: parakeet, currentLanguage: .auto,
            catalog: [parakeet, standard], installedFiles: [standard.localFileName!]
        )?.id, standard.id)
    }

    func testEffectiveModelUsesInstalledLanguageOverrideLikeSessionBuilder() {
        let englishNano = model("whisper.nano.en")
        let standard = model("whisper.standard")
        let override = VoiceLanguageOverride(languageCode: "en", modelID: englishNano.id)
        let files: Set<String> = [englishNano.localFileName!, standard.localFileName!]
        XCTAssertEqual(policy.effectiveModel(
            for: .english, selectedModelID: standard.id, overrides: [override],
            catalog: models, installedFiles: files)?.id, englishNano.id)
        XCTAssertEqual(policy.effectiveModel(
            for: .auto, selectedModelID: standard.id, overrides: [override],
            catalog: models, installedFiles: files)?.id, standard.id)
    }

    func testLanguageCapabilityUsesInstalledAvailableOverrideBeforeSelectedModel() {
        let englishOnly = model("whisper.nano.en")
        let standard = model("whisper.standard")

        XCTAssertTrue(policy.supports(
            .language(.german),
            currentLanguage: .german,
            selectedModelID: englishOnly.id,
            overrides: [VoiceLanguageOverride(languageCode: "de", modelID: standard.id)],
            catalog: [englishOnly, standard],
            installedFiles: [englishOnly.localFileName!, standard.localFileName!],
            selectableInstalledModelIDs: [standard.id],
            availableProviderIDs: [standard.providerID]
        ))
    }

    func testLanguageCapabilityFallsBackToSelectedModelWhenOverrideIsMissing() {
        let standard = model("whisper.standard")

        XCTAssertTrue(policy.supports(
            .language(.german),
            currentLanguage: .german,
            selectedModelID: standard.id,
            overrides: [VoiceLanguageOverride(languageCode: "de", modelID: "missing-model")],
            catalog: [standard],
            installedFiles: [standard.localFileName!],
            selectableInstalledModelIDs: [standard.id],
            availableProviderIDs: [standard.providerID]
        ))
    }

    func testLanguageCapabilityRequiresSelectedModelInstallationAndProvider() {
        let standard = model("whisper.standard")

        XCTAssertFalse(policy.supports(
            .language(.german),
            currentLanguage: .german,
            selectedModelID: standard.id,
            overrides: [],
            catalog: [standard],
            installedFiles: [standard.localFileName!],
            selectableInstalledModelIDs: [standard.id],
            availableProviderIDs: []
        ))
        XCTAssertFalse(policy.supports(
            .language(.german),
            currentLanguage: .german,
            selectedModelID: standard.id,
            overrides: [],
            catalog: [standard],
            installedFiles: [],
            selectableInstalledModelIDs: [],
            availableProviderIDs: [standard.providerID]
        ))
        XCTAssertFalse(policy.supports(
            .language(.german),
            currentLanguage: .german,
            selectedModelID: standard.id,
            overrides: [],
            catalog: [standard],
            installedFiles: [standard.localFileName!],
            selectableInstalledModelIDs: [],
            availableProviderIDs: [standard.providerID]
        ))
    }

    func testUnavailableLanguageOverrideDoesNotMakeUnsupportedSelectionUsable() {
        let englishOnly = model("fermion.phonon2")
        let standard = model("whisper.standard")

        XCTAssertFalse(policy.supports(
            .language(.german),
            currentLanguage: .german,
            selectedModelID: englishOnly.id,
            overrides: [VoiceLanguageOverride(languageCode: "de", modelID: standard.id)],
            catalog: [englishOnly, standard],
            installedFiles: [englishOnly.localFileName!, standard.localFileName!],
            selectableInstalledModelIDs: [englishOnly.id],
            availableProviderIDs: [englishOnly.providerID]
        ))
    }

    func testAutomaticLanguageCapabilityIgnoresLanguageOverrides() {
        let englishOnly = model("whisper.nano.en")
        let standard = model("whisper.standard")

        XCTAssertFalse(policy.supports(
            .language(.auto),
            currentLanguage: .auto,
            selectedModelID: englishOnly.id,
            overrides: [VoiceLanguageOverride(languageCode: "auto", modelID: standard.id)],
            catalog: [englishOnly, standard],
            installedFiles: [englishOnly.localFileName!, standard.localFileName!],
            selectableInstalledModelIDs: [englishOnly.id, standard.id],
            availableProviderIDs: [englishOnly.providerID, standard.providerID]
        ))
    }

    func testFeatureCapabilitiesUseEffectiveModelWithoutLanguageProviderGate() {
        let parakeet = model("parakeet.multilingual")
        let standard = model("whisper.standard")
        let installedFiles: Set<String> = [parakeet.localFileName!, standard.localFileName!]
        let overrides = [VoiceLanguageOverride(languageCode: "en", modelID: standard.id)]

        let choices: [VoiceModelCapabilityChoice] = [
            .translation(.english), .liveText, .quality(.accurate),
        ]
        for choice in choices {
            XCTAssertTrue(policy.supports(
                choice,
                currentLanguage: .english,
                selectedModelID: parakeet.id,
                overrides: overrides,
                catalog: [parakeet, standard],
                installedFiles: installedFiles,
                selectableInstalledModelIDs: [parakeet.id, standard.id],
                availableProviderIDs: []
            ))
        }
    }

    func testModelSelectionUpdatesExistingOverrideAndPreservesOtherLanguages() {
        let standard = model("whisper.standard")
        let overrides = [
            VoiceLanguageOverride(languageCode: "en", modelID: "existing-english"),
            VoiceLanguageOverride(languageCode: "de", modelID: "existing-german"),
            VoiceLanguageOverride(languageCode: "fr", modelID: "existing-french"),
        ]

        let updated = policy.languageOverridesAfterModelSelection(
            previousLanguage: .german,
            selectedLanguage: .german,
            hadOverride: true,
            selectedModel: standard,
            currentOverrides: overrides
        )

        XCTAssertEqual(updated, [
            overrides[0],
            overrides[2],
            VoiceLanguageOverride(languageCode: "de", modelID: standard.id),
        ])
    }

    func testModelSelectionRemovesExistingOverrideWhenModelCannotServeLanguage() {
        let englishOnly = model("whisper.nano.en")
        let overrides = [
            VoiceLanguageOverride(languageCode: "de", modelID: "existing-german"),
            VoiceLanguageOverride(languageCode: "en", modelID: "existing-english"),
        ]

        let updated = policy.languageOverridesAfterModelSelection(
            previousLanguage: .german,
            selectedLanguage: .german,
            hadOverride: true,
            selectedModel: englishOnly,
            currentOverrides: overrides
        )

        XCTAssertEqual(updated, [overrides[1]])
    }

    func testModelSelectionDoesNotCreateOverrideWhenNoneExisted() {
        let standard = model("whisper.standard")
        let overrides = [VoiceLanguageOverride(languageCode: "en", modelID: "existing-english")]

        XCTAssertNil(policy.languageOverridesAfterModelSelection(
            previousLanguage: .german,
            selectedLanguage: .german,
            hadOverride: false,
            selectedModel: standard,
            currentOverrides: overrides
        ))
    }

    func testModelSelectionLeavesOtherLanguageAndAutomaticOverridesUntouched() {
        let standard = model("whisper.standard")
        let overrides = [VoiceLanguageOverride(languageCode: "de", modelID: "existing-german")]

        XCTAssertNil(policy.languageOverridesAfterModelSelection(
            previousLanguage: .german,
            selectedLanguage: .english,
            hadOverride: true,
            selectedModel: standard,
            currentOverrides: overrides
        ))
        XCTAssertNil(policy.languageOverridesAfterModelSelection(
            previousLanguage: .auto,
            selectedLanguage: .auto,
            hadOverride: true,
            selectedModel: standard,
            currentOverrides: overrides
        ))
    }

    func testCapabilitySelectionRetargetsExistingOverrideAndPreservesOtherLanguages() {
        let standard = model("whisper.standard")
        let overrides = [
            VoiceLanguageOverride(languageCode: "en", modelID: "existing-english"),
            VoiceLanguageOverride(languageCode: "de", modelID: "existing-german"),
            VoiceLanguageOverride(languageCode: "fr", modelID: "existing-french"),
        ]

        let updated = policy.languageOverridesAfterCapabilitySelection(
            choice: .liveText,
            currentLanguage: .german,
            hadOverride: true,
            selectedModel: standard,
            currentOverrides: overrides
        )

        XCTAssertEqual(updated, [
            overrides[0],
            overrides[2],
            VoiceLanguageOverride(languageCode: "de", modelID: standard.id),
        ])
    }

    func testLanguageCapabilitySelectionClearsTargetLanguageOverride() {
        let standard = model("whisper.standard")
        let overrides = [
            VoiceLanguageOverride(languageCode: "de", modelID: "existing-german"),
            VoiceLanguageOverride(languageCode: "en", modelID: "existing-english"),
        ]

        XCTAssertEqual(policy.languageOverridesAfterCapabilitySelection(
            choice: .language(.english),
            currentLanguage: .german,
            hadOverride: true,
            selectedModel: standard,
            currentOverrides: overrides
        ), [overrides[0]])
    }

    func testCapabilitySelectionWithoutPriorOverrideDoesNotCreateOne() {
        let standard = model("whisper.standard")
        let overrides = [
            VoiceLanguageOverride(languageCode: "en", modelID: "existing-english"),
            VoiceLanguageOverride(languageCode: "de", modelID: "stale-german"),
        ]

        XCTAssertEqual(policy.languageOverridesAfterCapabilitySelection(
            choice: .quality(.accurate),
            currentLanguage: .german,
            hadOverride: false,
            selectedModel: standard,
            currentOverrides: overrides
        ), [overrides[0]])
    }

    func testCapabilitySelectionRetargetsExistingOverrideWithoutRecheckingLanguageSupport() {
        let englishOnly = model("whisper.nano.en")
        let overrides = [VoiceLanguageOverride(languageCode: "de", modelID: "existing-german")]

        XCTAssertEqual(policy.languageOverridesAfterCapabilitySelection(
            choice: .translation(.english),
            currentLanguage: .german,
            hadOverride: true,
            selectedModel: englishOnly,
            currentOverrides: overrides
        ), [VoiceLanguageOverride(languageCode: "de", modelID: englishOnly.id)])
    }

    func testCapabilitySelectionDoesNotModifyAutomaticLanguageOverrides() {
        let standard = model("whisper.standard")
        let overrides = [VoiceLanguageOverride(languageCode: "de", modelID: "existing-german")]

        XCTAssertNil(policy.languageOverridesAfterCapabilitySelection(
            choice: .liveText,
            currentLanguage: .auto,
            hadOverride: true,
            selectedModel: standard,
            currentOverrides: overrides
        ))
    }

    func testNativeEnglishModelRequiresEnglishAndNeverSilentlyFallsBack() {
        let phonon = VoiceModelDescriptor(
            id: "fermion.phonon2", providerID: "fermion.phonon2",
            displayName: "Phonon-2", languageCode: "en", languageScope: .english,
            supportsTranslationToEnglish: false,
            supportsAutomaticLanguageDetection: false,
            supportsLanguageSelection: false,
            speedScore: 9, accuracyScore: 8, sizeLabel: "360 MB",
            installState: .downloadable, localFileName: "phonon-2",
            runtimeID: "fluidAudio")
        let standard = model("whisper.standard")
        let catalog = [phonon, standard]
        let installed: Set<String> = ["phonon-2", standard.localFileName!]
        XCTAssertTrue(policy.supports(
            .language(.english), model: phonon, currentLanguage: .german))
        XCTAssertFalse(policy.supports(
            .language(.auto), model: phonon, currentLanguage: .german))
        XCTAssertTrue(policy.supports(language: .english, model: phonon))
        for language in [DictationLanguage.german, .auto] {
            XCTAssertFalse(policy.supports(language: language, model: phonon))
            XCTAssertNil(policy.effectiveModel(
                for: language, selectedModelID: phonon.id,
                overrides: [VoiceLanguageOverride(languageCode: language.rawValue, modelID: standard.id)],
                catalog: catalog, installedFiles: installed))
        }
        XCTAssertEqual(policy.effectiveModel(
            for: .english, selectedModelID: phonon.id, overrides: [],
            catalog: catalog, installedFiles: installed)?.id, phonon.id)
    }

    func testNativeReduxSupportsExplicitGermanAndAutomaticDetection() {
        let redux = model("moondream.parakeet-redux")

        XCTAssertTrue(policy.supports(language: .german, model: redux))
        XCTAssertTrue(policy.supports(language: .auto, model: redux))
        XCTAssertEqual(policy.effectiveModel(
            for: .german, selectedModelID: redux.id, overrides: [],
            catalog: [redux], installedFiles: [redux.localFileName!])?.id, redux.id)
    }

    private func model(_ id: String) -> VoiceModelDescriptor {
        LocalVoiceModelCatalog.model(id: id)!
    }
}
#endif
