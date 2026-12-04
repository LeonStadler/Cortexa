#if canImport(XCTest)
import ASRCore
import XCTest
@testable import AppShellSupport

@MainActor
final class VoiceModelSelectionCoordinatorTests: XCTestCase {
    private let catalog = LocalVoiceModelCatalog.availableModels(includeParakeet: true)

    func testModelSelectionPromptResponseIsDiscardedWhenRevisionChangesDuringPrompt() {
        let selected = model("whisper.nano")
        var revision: UInt64 = 1
        var appliedSelections: [(String, DictationLanguage)] = []
        let coordinator = makeCoordinator(
            context: context(revision: revision),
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
        applyCapability: @escaping (VoiceModelCapabilityChoice, VoiceModelDescriptor?) -> Void = { _, _ in }
    ) -> VoiceModelSelectionCoordinator {
        VoiceModelSelectionCoordinator(
            currentContext: currentContext ?? { context },
            isRevisionCurrent: { $0 == revision() },
            isModelInstalled: isInstalled,
            installModel: installModel,
            applyModelSelection: applyModelSelection,
            applyCapability: applyCapability,
            saveAutoResolveChoice: { _ in },
            presentModelSelection: presentModelSelection,
            presentCapabilityChange: presentCapabilityChange,
            showModelManagement: { _ in })
    }

    private func context(
        revision: UInt64,
        activeVoiceModel: VoiceModelDescriptor? = nil,
        selectedVoiceModel: VoiceModelDescriptor? = nil
    ) -> VoiceModelSelectionContext {
        VoiceModelSelectionContext(
            voiceSelectionRevision: revision,
            activeVoiceModel: activeVoiceModel,
            selectedVoiceModel: selectedVoiceModel,
            selectedLanguage: .auto,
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
            installedVoiceModelFileNames: [],
            autoResolveVoiceModelConflicts: false,
            translationOutputMode: .original,
            streamingEnabled: false,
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
