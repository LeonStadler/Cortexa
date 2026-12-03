#if canImport(XCTest)
    import ASRCore
    import Foundation
    import XCTest
    @testable import AppShellSupport

    @MainActor
    final class SpeechModelControllerTests: XCTestCase {
        func testModelCatalogProjectionsUseEffectiveModelAndKeepSelectionSeparate() {
            let selectedModel = LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID)!
            let languageModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let defaultsName = "SpeechModelControllerTests.projection-\(UUID().uuidString)"
            let userDefaults = UserDefaults(suiteName: defaultsName)!
            defer { userDefaults.removePersistentDomain(forName: defaultsName) }
            let controller = SpeechModelController(
                voiceModelInstaller: VoiceModelInstaller(),
                removalOperations: SpeechModelRemovalOperations(
                    removeWhisperModel: { _ in },
                    removeNativeModel: { _ in },
                    refreshInstalledFileNames: { [] }),
                initialSelectionSettings: SpeechModelSelectionSettingsSnapshot(
                    selectedLanguage: .german,
                    selectedVoiceProviderID: selectedModel.providerID,
                    selectedVoiceModelID: selectedModel.id,
                    voiceLanguageOverrides: [
                        VoiceLanguageOverride(languageCode: "de", modelID: languageModel.id)
                    ]),
                preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults),
                initialState: SpeechModelControllerInitialState(
                    voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                    voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                    installedVoiceModelFileNames: [
                        selectedModel.localFileName!, languageModel.localFileName!
                    ],
                    voiceModelOperationStates: [:]),
                appendDiagnostic: { _ in })

            XCTAssertEqual(controller.selectedVoiceModel?.id, selectedModel.id)
            XCTAssertEqual(controller.activeVoiceModel?.id, languageModel.id)
            XCTAssertEqual(
                controller.selectedVoiceModelLanguageOptions.first,
                .auto)
            XCTAssertEqual(
                controller.selectedVoiceModelLanguageOptions,
                [.auto] + controller.selectedVoiceModelLanguageOptions.filter { $0 != .auto })
            XCTAssertEqual(
                controller.selectedVoiceModelSupportsTranslation,
                languageModel.supportsTranslationToEnglish)
            XCTAssertEqual(
                controller.selectedVoiceModelSupportsLiveTranscription,
                languageModel.supportsLiveTranscription)
            XCTAssertEqual(
                controller.selectedLanguageVoiceOverride,
                VoiceLanguageOverride(languageCode: "de", modelID: languageModel.id))
        }

        func testModelCatalogProjectionFallbackKeepsAllLanguagesWhenCatalogIsEmpty() {
            let defaultsName = "SpeechModelControllerTests.empty-catalog-\(UUID().uuidString)"
            let userDefaults = UserDefaults(suiteName: defaultsName)!
            defer { userDefaults.removePersistentDomain(forName: defaultsName) }
            let controller = SpeechModelController(
                voiceModelInstaller: VoiceModelInstaller(),
                removalOperations: SpeechModelRemovalOperations(
                    removeWhisperModel: { _ in },
                    removeNativeModel: { _ in },
                    refreshInstalledFileNames: { [] }),
                initialSelectionSettings: SpeechModelSelectionSettingsSnapshot(
                    selectedLanguage: .auto,
                    selectedVoiceProviderID: "missing",
                    selectedVoiceModelID: "missing",
                    voiceLanguageOverrides: []),
                preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults),
                initialState: SpeechModelControllerInitialState(
                    voiceProviders: [],
                    voiceModels: [],
                    installedVoiceModelFileNames: [],
                    voiceModelOperationStates: [:]),
                appendDiagnostic: { _ in })

            XCTAssertNil(controller.selectedVoiceModel)
            XCTAssertNil(controller.activeVoiceModel)
            XCTAssertEqual(
                controller.selectedVoiceModelLanguageOptions,
                [.auto] + DictationLanguage.allCases.filter { $0 != .auto })
            XCTAssertEqual(
                controller.speechTranslationUnavailableReason,
                "Kein Speech-Modell ausgewählt.")
            XCTAssertNil(controller.selectedLanguageVoiceOverride)
        }

        func testSelectionSettingsOwnerPersistsLanguageModelAndOverrides() throws {
            let suiteName = "SpeechModelControllerTests.selection-\(UUID().uuidString)"
            let userDefaults = UserDefaults(suiteName: suiteName)!
            defer { userDefaults.removePersistentDomain(forName: suiteName) }
            let selectedModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let baseModel = LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID)!
            let controller = SpeechModelController(
                voiceModelInstaller: VoiceModelInstaller(),
                removalOperations: SpeechModelRemovalOperations(
                    removeWhisperModel: { _ in },
                    removeNativeModel: { _ in },
                    refreshInstalledFileNames: { [baseModel.localFileName!, selectedModel.localFileName!] }),
                initialSelectionSettings: SpeechModelSelectionSettingsSnapshot(
                    selectedLanguage: .german,
                    selectedVoiceProviderID: "provider-before-selection",
                    selectedVoiceModelID: baseModel.id,
                    voiceLanguageOverrides: []),
                preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults),
                initialState: SpeechModelControllerInitialState(
                    voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                    voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                    installedVoiceModelFileNames: [baseModel.localFileName!, selectedModel.localFileName!],
                    voiceModelOperationStates: [:]),
                appendDiagnostic: { _ in })

            controller.setSelectedLanguage(.english)
            controller.setSelectedVoiceModel(selectedModel)
            controller.setVoiceLanguageOverrides([
                VoiceLanguageOverride(languageCode: "de", modelID: selectedModel.id)
            ])

            XCTAssertEqual(
                userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedLanguage),
                DictationLanguage.english.rawValue)
            XCTAssertEqual(
                userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedVoiceProviderID),
                selectedModel.providerID)
            XCTAssertEqual(
                userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedVoiceModelID),
                selectedModel.id)
            let savedOverrides = try? JSONDecoder().decode(
                [VoiceLanguageOverride].self,
                from: XCTUnwrap(userDefaults.data(forKey: MacAppPreferencesStore.Keys.voiceLanguageOverrides)))
            XCTAssertEqual(savedOverrides, [VoiceLanguageOverride(languageCode: "de", modelID: selectedModel.id)])
        }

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
            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .german)
            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, phonon.id)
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

            let controller = makeController(state: state)
            controller.setSelectedVoiceModel(phonon)

            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, phonon.id)
            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .english)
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

            XCTAssertEqual(controller.selectionSettings.selectedVoiceProviderID, LocalVoiceModelCatalog.defaultProviderID)
            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, LocalVoiceModelCatalog.defaultModelID)
            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .german)
            XCTAssertEqual(state.translationOutputMode, .english)
            XCTAssertTrue(controller.selectionSettings.voiceLanguageOverrides.isEmpty)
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
                controller.selectionSettings.voiceLanguageOverrides,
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
                controller.selectionSettings.voiceLanguageOverrides,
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
                installedVoiceModelFileNames: [englishModel.localFileName!],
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

            XCTAssertEqual(controller.installedVoiceModelFileNames, [englishModel.localFileName!])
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

            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .english)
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

            let controller = makeController(state: state)
            controller.sanitizeSpeechModelSelections()

            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .german)
            XCTAssertEqual(controller.selectionSettings.voiceLanguageOverrides.first?.modelID, germanModel.id)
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
                installedVoiceModelFileNames: [proModel.localFileName!],
                voiceModelOperationStates: [proModel.id: .removing]
            )

            let controller = makeController(state: state)

            XCTAssertFalse(controller.isVoiceModelInstalled(proModel))
            XCTAssertEqual(controller.voiceModelOperationStore.states[proModel.id], .removing)
        }

        func testRemovalKeepsBusyStateUntilSuccessRefreshThenClearsOverrides() async {
            let proModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = SpeechModelControllerState(
                selectedLanguage: .english,
                translationOutputMode: .original,
                selectedVoiceProviderID: proModel.providerID,
                selectedVoiceModelID: proModel.id,
                voiceLanguageOverrides: [
                    VoiceLanguageOverride(languageCode: "de", modelID: proModel.id)
                ],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [proModel.localFileName!, "ggml-base.bin"],
                voiceModelOperationStates: [:])
            let gate = ModelRemovalGate()
            var removalStarted = false
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in
                    removalStarted = true
                    await gate.wait()
                },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: { ["ggml-base.bin"] })
            let controller = makeController(state: state, removalOperations: operations)
            let removalTask = Task { await controller.removeVoiceModel(proModel) }
            while !removalStarted { await Task.yield() }

            XCTAssertEqual(controller.voiceModelOperationStore.states[proModel.id], .removing)
            XCTAssertFalse(controller.isVoiceModelInstalled(proModel))
            await gate.release()
            await removalTask.value

            XCTAssertEqual(controller.installedVoiceModelFileNames, ["ggml-base.bin"])
            XCTAssertTrue(controller.selectionSettings.voiceLanguageOverrides.isEmpty)
            XCTAssertNil(controller.voiceModelOperationStore.states[proModel.id])
            XCTAssertTrue(state.diagnostics.contains("Speech-Modell \(proModel.displayName) wurde entfernt."))
        }

        func testSuccessfulRemovalReportsCatalogRefreshFailureWithoutCallingRemovalFailed() async {
            let proModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = removalTestState(proModel: proModel)
            var refreshCount = 0
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    refreshCount += 1
                    throw ModelRemovalTestError.refreshFailed
                })
            let controller = makeController(state: state, removalOperations: operations)

            await controller.removeVoiceModel(proModel)

            XCTAssertEqual(refreshCount, 2)
            XCTAssertFalse(controller.isVoiceModelInstalled(proModel))
            XCTAssertTrue(controller.selectionSettings.voiceLanguageOverrides.isEmpty)
            XCTAssertNil(controller.voiceModelOperationStore.states[proModel.id])
            XCTAssertTrue(state.diagnostics.contains {
                $0.contains("Speech-Modell \(proModel.displayName) wurde entfernt")
                    && $0.localizedCaseInsensitiveContains("katalog")
            })
            XCTAssertFalse(state.diagnostics.contains {
                $0.contains("Speech-Modell \(proModel.displayName) konnte nicht entfernt werden")
            })
        }

        func testStaleRemovalRefreshPreservesUnrelatedConcurrentRemoval() async {
            let firstModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let secondModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let state = SpeechModelControllerState(
                selectedLanguage: .english,
                translationOutputMode: .original,
                selectedVoiceProviderID: firstModel.providerID,
                selectedVoiceModelID: firstModel.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [
                    firstModel.localFileName!, secondModel.localFileName!, "ggml-base.bin",
                ],
                voiceModelOperationStates: [:])
            let refreshGate = ModelRemovalGate()
            var firstRefreshStarted = false
            var refreshCount = 0
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    refreshCount += 1
                    if refreshCount == 1 {
                        firstRefreshStarted = true
                        await refreshGate.wait()
                        return [
                            firstModel.localFileName!, secondModel.localFileName!, "ggml-base.bin",
                        ]
                    }
                    return ["ggml-base.bin"]
                })
            let controller = makeController(state: state, removalOperations: operations)
            let firstRemovalTask = Task { await controller.removeVoiceModel(firstModel) }
            while !firstRefreshStarted { await Task.yield() }

            await controller.removeVoiceModel(secondModel)
            await refreshGate.release()
            await firstRemovalTask.value

            XCTAssertEqual(controller.installedVoiceModelFileNames, ["ggml-base.bin"])
            XCTAssertNil(controller.voiceModelOperationStore.states[firstModel.id])
            XCTAssertNil(controller.voiceModelOperationStore.states[secondModel.id])
        }

        func testCatalogRefreshPreservesConcurrentModelRemoval() async {
            let firstModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let secondModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let state = SpeechModelControllerState(
                selectedLanguage: .english,
                translationOutputMode: .original,
                selectedVoiceProviderID: firstModel.providerID,
                selectedVoiceModelID: firstModel.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [
                    firstModel.localFileName!, secondModel.localFileName!, "ggml-base.bin",
                ],
                voiceModelOperationStates: [:])
            let refreshGate = ModelRemovalGate()
            let legacyDiagnosticsKey = "wispr.speech.legacyModelDiagnostics"
            let previousLegacyDiagnostics = UserDefaults.standard.object(forKey: legacyDiagnosticsKey)
            defer {
                UserDefaults.standard.set(previousLegacyDiagnostics, forKey: legacyDiagnosticsKey)
            }
            var reportedModelIDs = UserDefaults.standard.stringArray(forKey: legacyDiagnosticsKey) ?? []
            reportedModelIDs.removeAll { $0 == firstModel.id }
            UserDefaults.standard.set(reportedModelIDs, forKey: legacyDiagnosticsKey)
            var firstRefreshStarted = false
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    if !firstRefreshStarted {
                        firstRefreshStarted = true
                        await refreshGate.wait()
                        return [
                            firstModel.localFileName!, secondModel.localFileName!, "ggml-base.bin",
                        ]
                    }
                    return [firstModel.localFileName!, "ggml-base.bin"]
                })
            let controller = makeController(state: state, removalOperations: operations)

            controller.refreshVoiceModelCatalog()
            while !firstRefreshStarted { await Task.yield() }
            await controller.removeVoiceModel(secondModel)
            await refreshGate.release()
            while !state.diagnostics.contains(
                "Speech model from a previous version found on disk: \(firstModel.displayName).") {
                await Task.yield()
            }

            XCTAssertEqual(controller.installedVoiceModelFileNames, [firstModel.localFileName!, "ggml-base.bin"])
            XCTAssertNil(controller.voiceModelOperationStore.states[secondModel.id])
        }

        func testCatalogScanStartedBeforeUnlinkDoesNotResurrectOptimisticallyRemovedModel() async {
            let model = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = removalTestState(proModel: model)
            let removalGate = ModelRemovalGate()
            let scanGate = ModelRemovalGate()
            var removalStarted = false
            var catalogScanStarted = false
            var refreshCount = 0
            let legacyDiagnosticsKey = "wispr.speech.legacyModelDiagnostics"
            let previousLegacyDiagnostics = UserDefaults.standard.object(forKey: legacyDiagnosticsKey)
            defer {
                UserDefaults.standard.set(previousLegacyDiagnostics, forKey: legacyDiagnosticsKey)
            }
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in
                    removalStarted = true
                    await removalGate.wait()
                },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    refreshCount += 1
                    if refreshCount == 1 {
                        catalogScanStarted = true
                        await scanGate.wait()
                        return [model.localFileName!, "ggml-base.bin"]
                    }
                    return ["ggml-base.bin"]
                })
            let controller = makeController(state: state, removalOperations: operations)
            let removalTask = Task { await controller.removeVoiceModel(model) }
            while !removalStarted { await Task.yield() }

            let catalogRefreshTask = controller.refreshVoiceModelCatalog()
            while !catalogScanStarted { await Task.yield() }
            await removalGate.release()
            await removalTask.value
            await scanGate.release()
            await catalogRefreshTask.value

            XCTAssertEqual(controller.installedVoiceModelFileNames, ["ggml-base.bin"])
            XCTAssertFalse(controller.isVoiceModelInstalled(model))
            XCTAssertNil(controller.voiceModelOperationStore.states[model.id])
        }

        func testRemovalFailureRefreshesActualCatalogAndClearsBusyState() async {
            let proModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = removalTestState(proModel: proModel)
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in throw ModelRemovalTestError.failed },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: { ["ggml-base.bin"] })
            let controller = makeController(state: state, removalOperations: operations)

            await controller.removeVoiceModel(proModel)

            XCTAssertEqual(controller.installedVoiceModelFileNames, ["ggml-base.bin"])
            XCTAssertFalse(controller.isVoiceModelInstalled(proModel))
            XCTAssertNil(controller.voiceModelOperationStore.states[proModel.id])
            XCTAssertTrue(state.diagnostics.contains {
                $0.contains("Speech-Modell \(proModel.displayName) konnte nicht entfernt werden")
            })
        }

        func testRemovalFailureRetriesCatalogRefreshAndUsesConfirmedInstalledState() async {
            let selectedModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = removalTestState(proModel: selectedModel)
            var refreshCount = 0
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in throw ModelRemovalTestError.failed },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    refreshCount += 1
                    if refreshCount == 1 {
                        throw ModelRemovalTestError.refreshFailed
                    }
                    return [selectedModel.localFileName!, "ggml-base.bin"]
                })
            let controller = makeController(state: state, removalOperations: operations)

            await controller.removeVoiceModel(selectedModel)

            XCTAssertEqual(refreshCount, 2)
            XCTAssertTrue(controller.isVoiceModelInstalled(selectedModel))
            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, selectedModel.id)
            XCTAssertNil(controller.voiceModelOperationStore.states[selectedModel.id])
            XCTAssertTrue(state.diagnostics.contains {
                $0.contains("Speech-Modell \(selectedModel.displayName) konnte nicht entfernt werden")
            })
        }

        func testRemovalFailureRestoresPriorSelectionOnlyWhenFileIsConfirmedInstalled() async {
            let selectedModel = LocalVoiceModelCatalog.model(id: "whisper.nano.en")!
            let overrideModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let state = SpeechModelControllerState(
                selectedLanguage: .english,
                translationOutputMode: .original,
                selectedVoiceProviderID: selectedModel.providerID,
                selectedVoiceModelID: selectedModel.id,
                voiceLanguageOverrides: [
                    VoiceLanguageOverride(languageCode: "de", modelID: overrideModel.id)
                ],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [
                    selectedModel.localFileName!,
                    overrideModel.localFileName!,
                    "ggml-base.bin",
                ],
                voiceModelOperationStates: [:])
            let priorOverrides = state.voiceLanguageOverrides
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in throw ModelRemovalTestError.failed },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    [selectedModel.localFileName!, overrideModel.localFileName!, "ggml-base.bin"]
                })
            let controller = makeController(state: state, removalOperations: operations)

            await controller.removeVoiceModel(selectedModel)

            XCTAssertEqual(controller.selectionSettings.selectedVoiceProviderID, selectedModel.providerID)
            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, selectedModel.id)
            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .english)
            XCTAssertEqual(controller.selectionSettings.voiceLanguageOverrides, priorOverrides)
            XCTAssertTrue(controller.isVoiceModelInstalled(selectedModel))
            XCTAssertNil(controller.voiceModelOperationStore.states[selectedModel.id])
        }

        func testRemovalFailureDoesNotOverwriteUserSelectionMadeWhilePending() async {
            let selectedModel = LocalVoiceModelCatalog.model(id: "whisper.nano.en")!
            let userSelectedModel = LocalVoiceModelCatalog.model(id: "whisper.nano")!
            let state = SpeechModelControllerState(
                selectedLanguage: .english,
                translationOutputMode: .original,
                selectedVoiceProviderID: selectedModel.providerID,
                selectedVoiceModelID: selectedModel.id,
                voiceLanguageOverrides: [],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [
                    selectedModel.localFileName!,
                    userSelectedModel.localFileName!,
                    "ggml-base.bin",
                ],
                voiceModelOperationStates: [:])
            let gate = ModelRemovalGate()
            var removalStarted = false
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in
                    removalStarted = true
                    await gate.wait()
                    throw ModelRemovalTestError.failed
                },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: {
                    [selectedModel.localFileName!, userSelectedModel.localFileName!, "ggml-base.bin"]
                })
            let controller = makeController(state: state, removalOperations: operations)
            let removalTask = Task { await controller.removeVoiceModel(selectedModel) }
            while !removalStarted { await Task.yield() }

            controller.setSelectedVoiceModel(userSelectedModel)
            await gate.release()
            await removalTask.value

            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, userSelectedModel.id)
            XCTAssertEqual(controller.selectionSettings.selectedVoiceProviderID, userSelectedModel.providerID)
            XCTAssertEqual(controller.selectionSettings.selectedLanguage, .english)
            XCTAssertTrue(controller.isVoiceModelInstalled(selectedModel))
            XCTAssertNil(controller.voiceModelOperationStore.states[selectedModel.id])
        }

        func testRemovalFailureKeepsModelUnavailableWhenRefreshAlsoFails() async {
            let proModel = LocalVoiceModelCatalog.model(id: "whisper.pro")!
            let state = removalTestState(proModel: proModel)
            let operations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in throw ModelRemovalTestError.failed },
                removeNativeModel: { _ in XCTFail("Whisper removal must use the Whisper operation.") },
                refreshInstalledFileNames: { throw ModelRemovalTestError.refreshFailed })
            let controller = makeController(state: state, removalOperations: operations)

            await controller.removeVoiceModel(proModel)

            XCTAssertEqual(controller.installedVoiceModelFileNames, ["ggml-base.bin"])
            XCTAssertFalse(controller.isVoiceModelInstalled(proModel))
            XCTAssertEqual(controller.selectionSettings.selectedVoiceModelID, LocalVoiceModelCatalog.defaultModelID)
            XCTAssertNil(controller.voiceModelOperationStore.states[proModel.id])
            XCTAssertTrue(state.diagnostics.contains {
                $0.contains("Speech-Modell \(proModel.displayName) konnte nicht entfernt werden")
            })
        }

        private func makeController(state: SpeechModelControllerState) -> SpeechModelController {
            let removalOperations = SpeechModelRemovalOperations(
                removeWhisperModel: { _ in },
                removeNativeModel: { _ in },
                refreshInstalledFileNames: { state.installedVoiceModelFileNames })
            return makeController(state: state, removalOperations: removalOperations)
        }

        private func makeController(
            state: SpeechModelControllerState,
            removalOperations: SpeechModelRemovalOperations
        ) -> SpeechModelController {
            SpeechModelController(
                voiceModelInstaller: VoiceModelInstaller(),
                removalOperations: removalOperations,
                initialSelectionSettings: SpeechModelSelectionSettingsSnapshot(
                    selectedLanguage: state.selectedLanguage,
                    selectedVoiceProviderID: state.selectedVoiceProviderID,
                    selectedVoiceModelID: state.selectedVoiceModelID,
                    voiceLanguageOverrides: state.voiceLanguageOverrides),
                preferencesStore: MacAppPreferencesStore(userDefaults: UserDefaults(
                    suiteName: "SpeechModelControllerTests.\(UUID().uuidString)")!),
                initialState: SpeechModelControllerInitialState(
                    voiceProviders: state.voiceProviders,
                    voiceModels: state.voiceModels,
                    installedVoiceModelFileNames: state.installedVoiceModelFileNames,
                    voiceModelOperationStates: state.voiceModelOperationStates),
                appendDiagnostic: { state.diagnostics.append($0) }
            )
        }

        private func removalTestState(proModel: VoiceModelDescriptor) -> SpeechModelControllerState {
            SpeechModelControllerState(
                selectedLanguage: .english,
                translationOutputMode: .original,
                selectedVoiceProviderID: proModel.providerID,
                selectedVoiceModelID: proModel.id,
                voiceLanguageOverrides: [
                    VoiceLanguageOverride(languageCode: "de", modelID: proModel.id)
                ],
                voiceProviders: LocalVoiceModelCatalog.availableProviders(),
                voiceModels: LocalVoiceModelCatalog.availableModels(includeParakeet: true),
                installedVoiceModelFileNames: [proModel.localFileName!, "ggml-base.bin"],
                voiceModelOperationStates: [:])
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

    private actor ModelRemovalGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            isOpen = true
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    private enum ModelRemovalTestError: Error {
        case failed
        case refreshFailed
    }
#endif
