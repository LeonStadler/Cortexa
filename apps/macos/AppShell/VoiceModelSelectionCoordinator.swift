import ASRCore
import Foundation

struct VoiceModelSelectionContext {
    let voiceSelectionRevision: UInt64
    let activeVoiceModel: VoiceModelDescriptor?
    let selectedVoiceModel: VoiceModelDescriptor?
    let selectedLanguage: DictationLanguage
    let voiceLanguageOverrides: [VoiceLanguageOverride]
    let voiceModels: [VoiceModelDescriptor]
    let voiceProviders: [VoiceProviderDescriptor]
    let installedVoiceModelFileNames: Set<String>
    let autoResolveVoiceModelConflicts: Bool
    let translationOutputMode: TranslationOutputMode
    let streamingEnabled: Bool
    let performanceProfile: DictationPerformance
    let appLanguage: AppLanguage
}

@MainActor
final class VoiceModelSelectionCoordinator {
    typealias ContextProvider = () -> VoiceModelSelectionContext?
    typealias RevisionValidator = (UInt64) -> Bool
    typealias ModelInstalled = (VoiceModelDescriptor) -> Bool
    typealias ModelInstaller = (VoiceModelDescriptor, @escaping @MainActor () -> Void) -> Void
    typealias ModelSelectionApplier = (VoiceModelDescriptor, DictationLanguage) -> Void
    typealias CapabilityApplier = (VoiceModelCapabilityChoice, VoiceModelDescriptor?) -> Void

    private let currentContext: ContextProvider
    private let isRevisionCurrent: RevisionValidator
    private let isModelInstalled: ModelInstalled
    private let installModel: ModelInstaller
    private let applyModelSelection: ModelSelectionApplier
    private let applyCapability: CapabilityApplier
    private let saveAutoResolveChoice: (Bool) -> Void
    private let presentModelSelection: (VoiceModelSelectionPromptRequest) -> VoiceModelSelectionPromptResponse
    private let presentCapabilityChange: (VoiceCapabilityChangePromptRequest) -> VoiceCapabilityChangePromptResponse
    private let showModelManagement: (AppLanguage) -> Void

    init(
        currentContext: @escaping ContextProvider,
        isRevisionCurrent: @escaping RevisionValidator,
        isModelInstalled: @escaping ModelInstalled,
        installModel: @escaping ModelInstaller,
        applyModelSelection: @escaping ModelSelectionApplier,
        applyCapability: @escaping CapabilityApplier,
        saveAutoResolveChoice: @escaping (Bool) -> Void,
        presentModelSelection: @escaping (VoiceModelSelectionPromptRequest) -> VoiceModelSelectionPromptResponse,
        presentCapabilityChange: @escaping (VoiceCapabilityChangePromptRequest) -> VoiceCapabilityChangePromptResponse,
        showModelManagement: @escaping (AppLanguage) -> Void
    ) {
        self.currentContext = currentContext
        self.isRevisionCurrent = isRevisionCurrent
        self.isModelInstalled = isModelInstalled
        self.installModel = installModel
        self.applyModelSelection = applyModelSelection
        self.applyCapability = applyCapability
        self.saveAutoResolveChoice = saveAutoResolveChoice
        self.presentModelSelection = presentModelSelection
        self.presentCapabilityChange = presentCapabilityChange
        self.showModelManagement = showModelManagement
    }

    func requestModelSelection(_ model: VoiceModelDescriptor) {
        guard let context = currentContext() else { return }
        guard model.installState != .unavailable,
              !isModelInstalled(model)
                || context.voiceProviders.contains(where: { $0.id == model.providerID && $0.isAvailable })
        else {
            showModelManagement(context.appLanguage)
            return
        }

        let policy = VoiceModelCapabilityPolicy()
        let languages = policy.supportedLanguages(for: model)
        guard let suggestedLanguage = policy.suggestedLanguage(
            for: model,
            currentLanguage: context.selectedLanguage
        ) else {
            showModelManagement(context.appLanguage)
            return
        }

        let conflicts = incompatibleActiveCapabilities(
            model: model,
            language: suggestedLanguage,
            context: context)
        let isInstalled = isModelInstalled(model)
        let requiresResolution = !conflicts.isEmpty || !languages.contains(context.selectedLanguage)
        if !requiresResolution {
            guard isRevisionCurrent(voiceSelectionRevision(context: context)) else { return }
            if isInstalled {
                applyModelSelection(model, suggestedLanguage)
            } else {
                installModel(model) { [weak self] in
                    guard let self,
                          self.isRevisionCurrent(voiceSelectionRevision(context: context)) else { return }
                    self.applyModelSelection(model, suggestedLanguage)
                }
            }
            return
        }

        let revision = voiceSelectionRevision(context: context)
        if context.autoResolveVoiceModelConflicts, isInstalled {
            applyModelSelection(model, suggestedLanguage)
            return
        }

        let alternatives = languages.contains(context.selectedLanguage)
            ? suggestedModelsPreservingCurrentCapabilities(
                from: model,
                language: suggestedLanguage,
                context: context)
            : []
        guard isRevisionCurrent(revision) else { return }
        let response = presentModelSelection(VoiceModelSelectionPromptRequest(
            selectedModel: promptOption(for: model, language: suggestedLanguage, context: context),
            originalLanguage: context.selectedLanguage,
            suggestedLanguage: suggestedLanguage,
            languages: languages,
            conflicts: conflicts,
            alternatives: alternatives.map {
                promptOption(for: $0, language: suggestedLanguage, context: context)
            },
            language: context.appLanguage))
        guard isRevisionCurrent(revision) else { return }

        let chosenModel: VoiceModelDescriptor
        let language: DictationLanguage
        let shouldAutoResolve: Bool
        switch response {
        case .useSelectedModel(let modelID, let languageCode, let shouldResolve):
            guard modelID == model.id,
                  let selectedLanguage = languages.first(where: { $0.rawValue == languageCode }) else { return }
            chosenModel = model
            language = selectedLanguage
            shouldAutoResolve = shouldResolve
        case .useAlternative(let modelID, let shouldResolve):
            guard let selectedModel = alternatives.first(where: { $0.id == modelID }) else { return }
            chosenModel = selectedModel
            language = suggestedLanguage
            shouldAutoResolve = shouldResolve
        case .cancel:
            return
        }

        applyOrInstallModelSelection(
            chosenModel,
            language: language,
            revision: revision,
            shouldAutoResolve: shouldAutoResolve)
    }

    func requestCapability(_ choice: VoiceModelCapabilityChoice) {
        guard let context = currentContext() else { return }
        guard let source = context.activeVoiceModel ?? context.selectedVoiceModel else {
            applyCapability(choice, nil)
            return
        }
        if supports(choice, context: context) {
            applyCapability(choice, nil)
            return
        }

        let policy = VoiceModelCapabilityPolicy()
        let revision = voiceSelectionRevision(context: context)
        let usableCatalog = context.voiceModels.filter { model in
            let installed = policy.isInstalled(model, files: context.installedVoiceModelFileNames)
            return !installed || context.voiceProviders.contains {
                $0.id == model.providerID && $0.isAvailable
            }
        }
        let suggestions = policy.suggestedModels(
            for: choice,
            currentModel: source,
            currentLanguage: choice.requiredLanguage(current: context.selectedLanguage),
            catalog: usableCatalog,
            installedFiles: context.installedVoiceModelFileNames)
        guard !suggestions.isEmpty else {
            showModelManagement(context.appLanguage)
            return
        }

        if context.autoResolveVoiceModelConflicts,
           let installedSuggestion = policy.bestInstalledSuggestion(
                for: choice,
                currentModel: source,
                currentLanguage: choice.requiredLanguage(current: context.selectedLanguage),
                catalog: usableCatalog,
                installedFiles: context.installedVoiceModelFileNames) {
            applyCapability(choice, installedSuggestion)
            return
        }

        let installedSuggestions = suggestions.filter(isModelInstalled)
        let modelOptions = installedSuggestions.isEmpty ? suggestions : installedSuggestions
        let response = presentCapabilityChange(VoiceCapabilityChangePromptRequest(
            options: modelOptions.map { model in
                VoiceModelPromptOption(
                    model: model,
                    isInstalled: isModelInstalled(model),
                    pausedCapabilities: incompatibleActiveCapabilities(
                        model: model,
                        language: choice.requiredLanguage(current: context.selectedLanguage),
                        context: context))
            },
            language: context.appLanguage))
        guard isRevisionCurrent(revision) else { return }

        let selectedModelID: String
        let shouldAutoResolve: Bool
        switch response {
        case .apply(let modelID, let shouldResolve):
            selectedModelID = modelID
            shouldAutoResolve = shouldResolve
        case .cancel:
            return
        }
        guard let selectedModel = modelOptions.first(where: { $0.id == selectedModelID }) else { return }
        applyOrInstallCapability(
            choice,
            model: selectedModel,
            revision: revision,
            sourceID: source.id,
            shouldAutoResolve: shouldAutoResolve)
    }

    private func applyOrInstallModelSelection(
        _ model: VoiceModelDescriptor,
        language: DictationLanguage,
        revision: UInt64,
        shouldAutoResolve: Bool
    ) {
        guard isModelInstalled(model) else {
            installModel(model) { [weak self] in
                guard let self, self.isRevisionCurrent(revision) else { return }
                self.saveAutoResolveChoice(shouldAutoResolve)
                self.applyModelSelection(model, language)
            }
            return
        }
        saveAutoResolveChoice(shouldAutoResolve)
        applyModelSelection(model, language)
    }

    private func applyOrInstallCapability(
        _ choice: VoiceModelCapabilityChoice,
        model: VoiceModelDescriptor,
        revision: UInt64,
        sourceID: String,
        shouldAutoResolve: Bool
    ) {
        guard isModelInstalled(model) else {
            installModel(model) { [weak self] in
                guard let self,
                      self.isRevisionCurrent(revision),
                      self.currentContext()?.activeVoiceModel?.id == sourceID else { return }
                self.saveAutoResolveChoice(shouldAutoResolve)
                self.applyCapability(choice, model)
            }
            return
        }
        saveAutoResolveChoice(shouldAutoResolve)
        applyCapability(choice, model)
    }

    private func supports(_ choice: VoiceModelCapabilityChoice, context: VoiceModelSelectionContext) -> Bool {
        VoiceModelCapabilityPolicy().supports(
            choice,
            currentLanguage: context.selectedLanguage,
            selectedModelID: context.selectedVoiceModel?.id ?? "",
            overrides: context.voiceLanguageOverrides,
            catalog: context.voiceModels,
            installedFiles: context.installedVoiceModelFileNames,
            selectableInstalledModelIDs: Set(context.voiceModels.filter(isModelInstalled).map(\.id)),
            availableProviderIDs: Set(context.voiceProviders.filter(\.isAvailable).map(\.id)))
    }

    private func incompatibleActiveCapabilities(
        model: VoiceModelDescriptor,
        language: DictationLanguage,
        context: VoiceModelSelectionContext
    ) -> [String] {
        VoiceModelCapabilityPolicy().incompatibleActiveChoices(
            model: model,
            proposedLanguage: language,
            translationOutput: context.translationOutputMode,
            streamingEnabled: context.streamingEnabled,
            performanceProfile: context.performanceProfile
        ).map { capabilityText(for: $0, language: context.appLanguage) }
    }

    private func suggestedModelsPreservingCurrentCapabilities(
        from selectedModel: VoiceModelDescriptor,
        language: DictationLanguage,
        context: VoiceModelSelectionContext
    ) -> [VoiceModelDescriptor] {
        let policy = VoiceModelCapabilityPolicy()
        let catalog = context.voiceModels.filter { model in
            !isModelInstalled(model)
                || context.voiceProviders.contains { $0.id == model.providerID && $0.isAvailable }
        }
        let selectableInstalledModelIDs = Set(catalog.filter(isModelInstalled).map(\.id))
        return policy.suggestedModelsPreservingActiveCapabilities(
            currentModel: selectedModel,
            currentLanguage: language,
            translationOutput: context.translationOutputMode,
            streamingEnabled: context.streamingEnabled,
            performanceProfile: context.performanceProfile,
            catalog: catalog,
            selectableInstalledModelIDs: selectableInstalledModelIDs,
            installedFiles: context.installedVoiceModelFileNames)
    }

    private func promptOption(
        for model: VoiceModelDescriptor,
        language: DictationLanguage,
        context: VoiceModelSelectionContext
    ) -> VoiceModelPromptOption {
        VoiceModelPromptOption(
            model: model,
            isInstalled: isModelInstalled(model),
            pausedCapabilities: incompatibleActiveCapabilities(model: model, language: language, context: context))
    }

    private func voiceSelectionRevision(context: VoiceModelSelectionContext) -> UInt64 {
        context.voiceSelectionRevision
    }

    private func capabilityText(for choice: VoiceModelCapabilityChoice, language: AppLanguage) -> String {
        switch choice {
        case .language:
            language.text("Eingabesprache", "Input language")
        case .translation:
            language.text("Übersetzung", "Translation")
        case .liveText:
            language.text("Live-Text", "Live text")
        case .quality:
            language.text("Qualitätsprofil", "Quality profile")
        }
    }
}
