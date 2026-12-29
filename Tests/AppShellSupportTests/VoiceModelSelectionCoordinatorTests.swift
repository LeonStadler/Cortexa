#if canImport(XCTest)
import ASRCore
import XCTest
@testable import AppShellSupport

@MainActor
final class VoiceModelSelectionCoordinatorTests: XCTestCase {
    private let catalog = LocalVoiceModelCatalog.availableModels(includeParakeet: true)

    func testModelSelectionPromptResponseIsDiscardedWhenRevisionChangesDuringPrompt() {
        let selected = model("parakeet.multilingual")
        var revision: UInt64 = 1
        var appliedSelections: [(String, DictationLanguage)] = []
        let coordinator = makeCoordinator(
            context: context(revision: revision, streamingEnabled: true),
            revision: { revision },
            presentModelSelection: { request in
                revision = 2
                return .useSelectedModel(
                    modelID: request.selectedModel.model.id,
                    languageCode: request.suggestedLanguage.rawValue,
                    shouldAutoResolve: false)
            },
            applyModelSelection: { model, language in
                appliedSelections.append((model.id, language))
            })

        coordinator.requestModelSelection(selected)

        XCTAssertTrue(appliedSelections.isEmpty)
    }

    func testModelSelectionPromptCancellationLeavesModelAndLanguageUntouched() {
        let selected = model("parakeet.multilingual")
        var currentLanguage = DictationLanguage.auto
        var currentModelID = "whisper.standard"
        var autoResolveWasSaved = false
        let coordinator = makeCoordinator(
            context: context(revision: 1, streamingEnabled: true),
            presentModelSelection: { _ in .cancel },
            applyModelSelection: { model, language in
                currentModelID = model.id
                currentLanguage = language
            },
            saveAutoResolveChoice: { autoResolveWasSaved = $0 })

        coordinator.requestModelSelection(selected)

        XCTAssertEqual(currentModelID, "whisper.standard")
        XCTAssertEqual(currentLanguage, .auto)
        XCTAssertFalse(autoResolveWasSaved)
    }

    func testSelectingAlternativeAppliesThatModelAndSuggestedLanguage() {
        let selected = model("parakeet.multilingual")
        let expectedAlternative = model("whisper.standard")
        let installedFiles = Set([expectedAlternative.localFileName].compactMap { $0 })
        var appliedSelection: (VoiceModelDescriptor, DictationLanguage)?
        let coordinator = makeCoordinator(
            context: context(
                revision: 1,
                selectedLanguage: .english,
                streamingEnabled: true,
                installedVoiceModelFileNames: installedFiles),
            isInstalled: { $0.id == expectedAlternative.id },
            presentModelSelection: { request in
                guard let alternative = request.alternatives.first else {
                    XCTFail("Expected a model that preserves the current streaming capability")
                    return .cancel
                }
                return .useAlternative(modelID: alternative.model.id, shouldAutoResolve: false)
            },
            applyModelSelection: { model, language in appliedSelection = (model, language) })

        coordinator.requestModelSelection(selected)

        XCTAssertEqual(appliedSelection?.0.id, expectedAlternative.id)
        XCTAssertEqual(appliedSelection?.1, .english)
    }

    func testSupportedCapabilityAppliesDirectlyWithoutPrompt() {
        let standard = model("whisper.standard")
        var appliedCapability: (VoiceModelCapabilityChoice, VoiceModelDescriptor?)?
        var promptCount = 0
        let coordinator = makeCoordinator(
            context: context(
                revision: 1,
                activeVoiceModel: standard,
                selectedVoiceModel: standard,
                installedVoiceModelFileNames: Set([standard.localFileName].compactMap { $0 })),
            isInstalled: { $0.id == standard.id },
            presentCapabilityChange: { _ in
                promptCount += 1
                return .cancel
            },
            applyCapability: { choice, model in appliedCapability = (choice, model) })

        coordinator.requestCapability(.translation(.english))

        XCTAssertEqual(promptCount, 0)
        XCTAssertEqual(appliedCapability?.0, .translation(.english))
        XCTAssertNil(appliedCapability?.1)
    }

    func testModelSelectionInstallCompletionIsDiscardedWhenRevisionChanges() {
        let selected = model("parakeet.multilingual")
        var revision: UInt64 = 1
        var installCompletion: (@MainActor () -> Void)?
        var appliedSelections: [(VoiceModelDescriptor, DictationLanguage)] = []
        var autoResolveWasSaved = false
        let coordinator = makeCoordinator(
            context: context(revision: revision, streamingEnabled: true),
            revision: { revision },
            presentModelSelection: { request in
                .useSelectedModel(
                    modelID: request.selectedModel.model.id,
                    languageCode: request.suggestedLanguage.rawValue,
                    shouldAutoResolve: true)
            },
            installModel: { _, completion in installCompletion = completion },
            applyModelSelection: { model, language in appliedSelections.append((model, language)) },
            saveAutoResolveChoice: { autoResolveWasSaved = $0 })

        coordinator.requestModelSelection(selected)
        XCTAssertNotNil(installCompletion)

        revision += 1
        installCompletion?()

        XCTAssertTrue(appliedSelections.isEmpty)
        XCTAssertFalse(autoResolveWasSaved)
    }

    func testCompatibleUninstalledModelInstallsWithoutConflictPrompt() {
        let selected = model("whisper.fast")
        XCTAssertEqual(selected.installState, .downloadable)
        XCTAssertTrue(VoiceModelCapabilityPolicy().supportedLanguages(for: selected).contains(.german))
        var installCompletion: (@MainActor () -> Void)?
        var promptCount = 0
        var autoResolveWasSaved = false
        var appliedSelection: (VoiceModelDescriptor, DictationLanguage)?
        let coordinator = makeCoordinator(
            context: context(revision: 8, selectedLanguage: .german),
            revision: { 8 },
            isInstalled: { _ in false },
            presentModelSelection: { _ in
                promptCount += 1
                return .cancel
            },
            installModel: { model, completion in
                XCTAssertEqual(model.id, selected.id)
                installCompletion = completion
            },
            applyModelSelection: { model, language in appliedSelection = (model, language) },
            saveAutoResolveChoice: { autoResolveWasSaved = $0 })

        coordinator.requestModelSelection(selected)

        XCTAssertEqual(promptCount, 0)
        XCTAssertNotNil(installCompletion)
        XCTAssertNil(appliedSelection)
        XCTAssertFalse(autoResolveWasSaved)

        installCompletion?()

        XCTAssertEqual(appliedSelection?.0.id, selected.id)
        XCTAssertEqual(appliedSelection?.1, .german)
        XCTAssertFalse(autoResolveWasSaved)
    }

    func testCapabilityInstallCompletionIsDiscardedWhenActiveSourceChanges() {
        let source = model("whisper.nano.en")
        let selected = model("whisper.standard")
        var activeSource = source
        let current = context(
            revision: 4,
            activeVoiceModel: source,
            selectedVoiceModel: source)
        var installCompletion: (@MainActor () -> Void)?
        var appliedChoices: [VoiceModelDescriptor] = []
        let coordinator = makeCoordinator(
            context: current,
            currentContext: {
                self.context(
                    revision: 4,
                    activeVoiceModel: activeSource,
                    selectedVoiceModel: activeSource)
            },
            revision: { 4 },
            isInstalled: { _ in false },
            presentCapabilityChange: { _ in .apply(modelID: selected.id, shouldAutoResolve: true) },
            installModel: { _, completion in installCompletion = completion },
            applyCapability: { _, model in
                if let model { appliedChoices.append(model) }
            })

        coordinator.requestCapability(.translation(.english))
        XCTAssertNotNil(installCompletion)

        activeSource = model("whisper.standard")
        installCompletion?()

        XCTAssertTrue(appliedChoices.isEmpty)
    }

    func testCapabilityInstallCompletionIsDiscardedWhenRevisionChanges() {
        let source = model("whisper.nano.en")
        let selected = model("whisper.standard")
        var revision: UInt64 = 4
        var installCompletion: (@MainActor () -> Void)?
        var appliedChoices: [VoiceModelDescriptor] = []
        let coordinator = makeCoordinator(
            context: context(
                revision: revision,
                activeVoiceModel: source,
                selectedVoiceModel: source),
            revision: { revision },
            isInstalled: { _ in false },
            presentCapabilityChange: { _ in .apply(modelID: selected.id, shouldAutoResolve: true) },
            installModel: { _, completion in installCompletion = completion },
            applyCapability: { _, model in
                if let model { appliedChoices.append(model) }
            })

        coordinator.requestCapability(.translation(.english))
        XCTAssertNotNil(installCompletion)

        revision += 1
        installCompletion?()

        XCTAssertTrue(appliedChoices.isEmpty)
    }

    private func makeCoordinator(
        context: VoiceModelSelectionContext,
        currentContext: (() -> VoiceModelSelectionContext?)? = nil,
        revision: @escaping () -> UInt64 = { 1 },
        isInstalled: @escaping (VoiceModelDescriptor) -> Bool = { _ in false },
        presentModelSelection: @escaping (VoiceModelSelectionPromptRequest) -> VoiceModelSelectionPromptResponse = { _ in .cancel },
        presentCapabilityChange: @escaping (VoiceCapabilityChangePromptRequest) -> VoiceCapabilityChangePromptResponse = { _ in .cancel },
        installModel: @escaping (VoiceModelDescriptor, @escaping @MainActor () -> Void) -> Void = { _, _ in },
        applyModelSelection: @escaping (VoiceModelDescriptor, DictationLanguage) -> Void = { _, _ in },
        applyCapability: @escaping (VoiceModelCapabilityChoice, VoiceModelDescriptor?) -> Void = { _, _ in },
        saveAutoResolveChoice: @escaping (Bool) -> Void = { _ in }
    ) -> VoiceModelSelectionCoordinator {
        VoiceModelSelectionCoordinator(
            currentContext: currentContext ?? { context },
            isRevisionCurrent: { $0 == revision() },
            isModelInstalled: isInstalled,
            installModel: installModel,
            applyModelSelection: applyModelSelection,
            applyCapability: applyCapability,
            saveAutoResolveChoice: saveAutoResolveChoice,
            presentModelSelection: presentModelSelection,
            presentCapabilityChange: presentCapabilityChange,
            showModelManagement: { _ in })
    }

    private func context(
        revision: UInt64,
        activeVoiceModel: VoiceModelDescriptor? = nil,
        selectedVoiceModel: VoiceModelDescriptor? = nil,
        selectedLanguage: DictationLanguage = .auto,
        streamingEnabled: Bool = false,
        installedVoiceModelFileNames: Set<String> = []
    ) -> VoiceModelSelectionContext {
        VoiceModelSelectionContext(
            voiceSelectionRevision: revision,
            activeVoiceModel: activeVoiceModel,
            selectedVoiceModel: selectedVoiceModel,
            selectedLanguage: selectedLanguage,
            voiceLanguageOverrides: [],
            voiceModels: catalog,
            voiceProviders: [
                VoiceProviderDescriptor(
                    id: VoiceProviderID.whisperCpp.rawValue,
                    displayName: "Whisper",
                    summary: "Local speech recognition",
                    isAvailable: true),
                VoiceProviderDescriptor(
                    id: VoiceProviderID.nvidiaParakeet.rawValue,
                    displayName: "Parakeet",
                    summary: "Local speech recognition",
                    isAvailable: true)
            ],
            installedVoiceModelFileNames: installedVoiceModelFileNames,
            autoResolveVoiceModelConflicts: false,
            translationOutputMode: .original,
            streamingEnabled: streamingEnabled,
            performanceProfile: .auto,
            appLanguage: .system)
    }

    private func model(_ id: String) -> VoiceModelDescriptor {
        guard let model = catalog.first(where: { $0.id == id }) else {
            XCTFail("Expected catalog model \(id)")
            return catalog[0]
        }
        return model
    }
}
#endif
