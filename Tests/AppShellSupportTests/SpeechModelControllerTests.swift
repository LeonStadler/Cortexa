#if canImport(XCTest)
    import ASRCore
    import Foundation
    import XCTest
    @testable import AppShellSupport

    @MainActor
    final class SpeechModelControllerTests: XCTestCase {
        func testNativeEnglishSelectionPreservesIncompatibleLanguageForExplicitChoice() {
            let phonon = LocalVoiceModelCatalog.model(id: "fermion.phonon2", includeParakeet: true)!
            let state = SpeechModelControllerState(
                selectedLanguage: .german,
                translationOutputMode: .original,
                selectedVoiceProviderID: phonon.providerID,
                selectedVoiceModelID: phonon.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [phonon.localFileName!],
                voiceModelOperationStates: [:])
            let controller = makeController(state: state)
            controller.sanitizeSpeechModelSelections()
            XCTAssertEqual(state.selectedLanguage, .german)
            XCTAssertEqual(state.selectedVoiceModelID, phonon.id)
            XCTAssertFalse(controller.canUseVoiceModel(phonon, for: .german))
            XCTAssertTrue(controller.canUseVoiceModel(phonon, for: .english))
        }

        func testSelectingPhononSwitchesLanguageToEnglish() {
            let phonon = LocalVoiceModelCatalog.model(id: "fermion.phonon2", includeParakeet: true)!
            let state = SpeechModelControllerState(
                selectedLanguage: .german,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [phonon.localFileName!],
                voiceModelOperationStates: [:])

            makeController(state: state).setSelectedVoiceModel(phonon)

            XCTAssertEqual(state.selectedVoiceModelID, phonon.id)
            XCTAssertEqual(state.selectedLanguage, .english)
        }

        func testFixedLanguageSelectionKeepsOverridesForThePreviousLanguage() {
            XCTAssertFalse(shouldUpdateVoiceModelLanguageOverride(
                previousLanguage: .german,
                selectedLanguage: .english,
                hadOverride: true
            ))
            XCTAssertTrue(shouldUpdateVoiceModelLanguageOverride(
                previousLanguage: .german,
                selectedLanguage: .german,
                hadOverride: true
            ))
        }

        func testVoiceModelOperationProgressPublishesOnlyMeaningfulDownloadUpdates() {
            let current = VoiceModelOperationKind.installing(
                VoiceModelInstallProgress(
                    phase: .downloading,
                    fractionCompleted: 0.42,
                    receivedBytes: 42,
                    totalBytes: 100
                )
            )

            XCTAssertFalse(
                shouldPublishVoiceModelOperation(
                    current: current,
                    proposed: .installing(
                        VoiceModelInstallProgress(
                            phase: .downloading,
                            fractionCompleted: 0.44,
                            receivedBytes: 44,
                            totalBytes: 100
                        )
                    )
                )
            )
            XCTAssertTrue(
                shouldPublishVoiceModelOperation(
                    current: current,
                    proposed: .installing(
                        VoiceModelInstallProgress(
                            phase: .downloading,
                            fractionCompleted: 0.47,
                            receivedBytes: 47,
                            totalBytes: 100
                        )
                    )
                )
            )
            XCTAssertTrue(
                shouldPublishVoiceModelOperation(
                    current: current,
                    proposed: .installing(
                        VoiceModelInstallProgress(
                            phase: .finalizing,
                            fractionCompleted: 0.98
                        )
                    )
                )
            )
        }

        func testSanitizeSpeechModelSelectionsFallsBackToValidDefaultsAndKeepsTranslationPreference() {
            let state = SpeechModelControllerState(
                selectedLanguage: .german,
                translationOutputMode: .english,
                selectedVoiceProviderID: "invalid-provider",
                selectedVoiceModelID: "invalid-model",
                voiceLanguageOverrides: [
                    VoiceLanguageOverride(languageCode: "de", modelID: "missing")
                ],
                voiceProviders: [],
                voiceModels: [],
                installedVoiceModelFileNames: ["ggml-base.en.bin"],
                voiceModelOperationStates: [:]
            )

            let controller = makeController(state: state)

            controller.sanitizeSpeechModelSelections()

            XCTAssertEqual(state.selectedVoiceProviderID, LocalVoiceModelCatalog.defaultProviderID)
            XCTAssertEqual(state.selectedVoiceModelID, LocalVoiceModelCatalog.defaultModelID)
            XCTAssertEqual(state.selectedLanguage, .german)
            XCTAssertEqual(state.translationOutputMode, .english)
            XCTAssertTrue(state.voiceLanguageOverrides.isEmpty)
            XCTAssertFalse(controller.voiceProviders.isEmpty)
            XCTAssertFalse(controller.voiceModels.isEmpty)
        }

        func testAssignSelectedVoiceModelToCurrentLanguageAddsOverrideAndLogsDiagnostic() {
            let state = SpeechModelControllerState(
                selectedLanguage: .german,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: ["ggml-base.bin"],
                voiceModelOperationStates: [:]
            )

            let controller = makeController(state: state)

            controller.assignSelectedVoiceModelToCurrentLanguage()

            XCTAssertEqual(
                state.voiceLanguageOverrides,
                [
                    VoiceLanguageOverride(
                        languageCode: "de", modelID: LocalVoiceModelCatalog.defaultModelID)
                ]
            )
            XCTAssertTrue(state.diagnostics.contains(where: { $0.contains("Deutsch") }))
        }

        func testClearSelectedLanguageVoiceOverrideRemovesOnlyCurrentLanguageEntry() {
            let state = SpeechModelControllerState(
                selectedLanguage: .german,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
                voiceLanguageOverrides: [
                    VoiceLanguageOverride(
                        languageCode: "de", modelID: LocalVoiceModelCatalog.defaultModelID),
                    VoiceLanguageOverride(languageCode: "en", modelID: "whisper.standard.en"),
                ],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: ["ggml-base.bin", "ggml-base.en.bin"],
                voiceModelOperationStates: [:]
            )

            let controller = makeController(state: state)

            controller.clearSelectedLanguageVoiceOverride()

            XCTAssertEqual(
                state.voiceLanguageOverrides,
                [VoiceLanguageOverride(languageCode: "en", modelID: "whisper.standard.en")]
            )
        }

        func testCanUseVoiceModelRequiresInstalledWhisperModelAndMatchingLanguage() {
            let englishModel = LocalVoiceModelCatalog.model(id: "whisper.standard.en")!
            let state = SpeechModelControllerState(
                selectedLanguage: .auto,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: englishModel.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: [],
                voiceModelOperationStates: [
                    englishModel.id: .installing(
                        VoiceModelInstallProgress(phase: .downloading, fractionCompleted: 0.42))
                ]
            )

            let controller = makeController(state: state)

            XCTAssertFalse(controller.canUseVoiceModel(englishModel, for: .german))
            XCTAssertFalse(controller.isVoiceModelInstalled(englishModel))
            XCTAssertTrue(controller.isVoiceModelBusy(englishModel))
            XCTAssertEqual(
                controller.voiceModelOperationStore.states[englishModel.id],
                .installing(VoiceModelInstallProgress(phase: .downloading, fractionCompleted: 0.42))
            )

            XCTAssertTrue(controller.installedVoiceModelFileNames.isEmpty)
            state.installedVoiceModelFileNames = ["ggml-base.en.bin"]
            state.voiceModelOperationStates = [:]

            let installedController = makeController(state: state)
            XCTAssertEqual(installedController.installedVoiceModelFileNames, ["ggml-base.en.bin"])
            XCTAssertTrue(installedController.isVoiceModelInstalled(englishModel))
            XCTAssertTrue(installedController.canUseVoiceModel(englishModel, for: .english))
            XCTAssertFalse(installedController.canUseVoiceModel(englishModel, for: .auto))
        }

        func testSanitizeSelectsEnglishForEnglishOnlyModelWithoutAutoDetection() {
            let englishModel = LocalVoiceModelCatalog.model(id: "whisper.standard.en")!
            let state = SpeechModelControllerState(
                selectedLanguage: .auto,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: englishModel.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: ["ggml-base.en.bin"],
                voiceModelOperationStates: [:]
            )
            let controller = makeController(state: state)

            controller.sanitizeSpeechModelSelections()

            XCTAssertEqual(state.selectedLanguage, .english)
        }

        func testSanitizeKeepsGermanWhenEnglishGlobalModelHasGermanOverride() {
            let englishModel = LocalVoiceModelCatalog.model(id: "whisper.nano.en")!
            let germanModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let state = SpeechModelControllerState(
                selectedLanguage: .german,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: englishModel.id,
                voiceLanguageOverrides: [
                    VoiceLanguageOverride(languageCode: "de", modelID: germanModel.id)
                ],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: [englishModel.localFileName!, germanModel.localFileName!],
                voiceModelOperationStates: [:]
            )

            makeController(state: state).sanitizeSpeechModelSelections()

            XCTAssertEqual(state.selectedLanguage, .german)
            XCTAssertEqual(state.voiceLanguageOverrides.first?.modelID, germanModel.id)
        }

        func testLanguageOptionsAndTranslationCapabilityFollowSelectedModel() {
            let englishModel = LocalVoiceModelCatalog.model(id: "whisper.standard.en")!
            let standardModel = LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID)!
            let state = SpeechModelControllerState(
                selectedLanguage: .auto,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: englishModel.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: ["ggml-base.en.bin", "ggml-base.bin"],
                voiceModelOperationStates: [:]
            )
            let controller = makeController(state: state)

            XCTAssertEqual(controller.voiceLanguageOptions(for: englishModel), [.english])
            XCTAssertFalse(englishModel.supportsTranslationToEnglish)

            XCTAssertEqual(
                controller.voiceLanguageOptions(for: standardModel),
                [.auto] + DictationLanguage.allCases.filter { $0 != .auto }
            )
            XCTAssertTrue(standardModel.supportsTranslationToEnglish)
        }

        func testIsVoiceModelInstalledReturnsFalseWithoutFileOnDisk() {
            let state = SpeechModelControllerState(
                selectedLanguage: .auto,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: [],
                voiceModelOperationStates: [:]
            )

            let controller = makeController(state: state)
            let standardModel = LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID)!

            XCTAssertFalse(controller.isVoiceModelInstalled(standardModel))
        }

        func testIsVoiceModelInstalledReturnsFalseWhileRemoving() {
            let proModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = SpeechModelControllerState(
                selectedLanguage: .auto,
                translationOutputMode: .original,
                selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: false),
                installedVoiceModelFileNames: ["ggml-base.bin"],
                voiceModelOperationStates: [proModel.id: .removing]
            )

            let controller = makeController(state: state)

            XCTAssertFalse(controller.isVoiceModelInstalled(proModel))
            XCTAssertEqual(controller.voiceModelOperationStore.states[proModel.id], .removing)
        }

        private func makeController(state: SpeechModelControllerState) -> SpeechModelController {
            SpeechModelController(
                voiceModelInstaller: VoiceModelInstaller(),
                currentSelectedLanguage: { state.selectedLanguage },
                setSelectedLanguage: { state.selectedLanguage = $0 },
                currentSelectedVoiceProviderID: { state.selectedVoiceProviderID },
                setSelectedVoiceProviderID: { state.selectedVoiceProviderID = $0 },
                currentSelectedVoiceModelID: { state.selectedVoiceModelID },
                setSelectedVoiceModelID: { state.selectedVoiceModelID = $0 },
                currentVoiceLanguageOverrides: { state.voiceLanguageOverrides },
                setVoiceLanguageOverrides: { state.voiceLanguageOverrides = $0 },
                initialState: SpeechModelControllerInitialState(
                    voiceProviders: state.voiceProviders,
                    voiceModels: state.voiceModels,
                    installedVoiceModelFileNames: state.installedVoiceModelFileNames,
                    voiceModelOperationStates: state.voiceModelOperationStates),
                appendDiagnostic: { state.diagnostics.append($0) }
            )
        }
    }

    private final class SpeechModelControllerState {
        var selectedLanguage: DictationLanguage
        var translationOutputMode: TranslationOutputMode
        var selectedVoiceProviderID: String
        var selectedVoiceModelID: String
        var voiceLanguageOverrides: [VoiceLanguageOverride]
        var voiceProviders: [VoiceProviderDescriptor]
        var voiceModels: [VoiceModelDescriptor]
        var installedVoiceModelFileNames: Set<String>
        var voiceModelOperationStates: [String: VoiceModelOperationKind]
        var diagnostics: [String] = []

        init(
            selectedLanguage: DictationLanguage,
            translationOutputMode: TranslationOutputMode,
            selectedVoiceProviderID: String,
            selectedVoiceModelID: String,
            voiceLanguageOverrides: [VoiceLanguageOverride],
            voiceProviders: [VoiceProviderDescriptor],
            voiceModels: [VoiceModelDescriptor],
            installedVoiceModelFileNames: Set<String>,
            voiceModelOperationStates: [String: VoiceModelOperationKind]
        ) {
            self.selectedLanguage = selectedLanguage
            self.translationOutputMode = translationOutputMode
            self.selectedVoiceProviderID = selectedVoiceProviderID
            self.selectedVoiceModelID = selectedVoiceModelID
            self.voiceLanguageOverrides = voiceLanguageOverrides
            self.voiceProviders = voiceProviders
            self.voiceModels = voiceModels
            self.installedVoiceModelFileNames = installedVoiceModelFileNames
            self.voiceModelOperationStates = voiceModelOperationStates
        }
    }
#endif
