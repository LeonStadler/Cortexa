import ASRCore
import SwiftUI

extension MacAppState {
    var activeVoiceModel: VoiceModelDescriptor? {
        VoiceModelCapabilityPolicy().effectiveModel(
            for: selectedLanguage,
            selectedModelID: selectedVoiceModelID,
            overrides: voiceLanguageOverrides,
            catalog: voiceModels,
            installedFiles: installedVoiceModelFileNames
        )
    }

    func supportsCapability(_ choice: VoiceModelCapabilityChoice) -> Bool {
        if case .language(let language) = choice {
            if language != .auto,
                let override = voiceLanguageOverrides.first(where: {
                    $0.languageCode == language.rawValue
                }),
                let model = voiceModels.first(where: { $0.id == override.modelID }),
                isVoiceModelInstalled(model),
                voiceProviders.contains(where: { $0.id == model.providerID && $0.isAvailable }),
                VoiceModelCapabilityPolicy().supports(language: language, model: model) {
                return true
            }
            guard let selectedVoiceModel,
                isVoiceModelInstalled(selectedVoiceModel),
                voiceProviders.contains(where: {
                    $0.id == selectedVoiceModel.providerID && $0.isAvailable
                }) else { return false }
            return VoiceModelCapabilityPolicy().supports(language: language, model: selectedVoiceModel)
        }
        guard let activeVoiceModel else { return false }
        return VoiceModelCapabilityPolicy().supports(
            choice, model: activeVoiceModel, currentLanguage: selectedLanguage)
    }

    var effectiveStreamingEnabled: Bool {
        streamingEnabled && supportsCapability(.liveText)
    }

    var effectiveTranslationOutputMode: TranslationOutputMode {
        supportsCapability(.translation(translationOutputMode)) ? translationOutputMode : .original
    }

    var effectivePerformanceProfile: DictationPerformance {
        supportsCapability(.quality(performanceProfile)) ? performanceProfile : .auto
    }

    var capabilityLanguageBinding: Binding<DictationLanguage> {
        Binding(get: { self.selectedLanguage }, set: { self.requestVoiceCapability(.language($0)) })
    }

    var capabilityTranslationBinding: Binding<TranslationOutputMode> {
        Binding(get: { self.effectiveTranslationOutputMode },
            set: { self.requestVoiceCapability(.translation($0)) })
    }

    var capabilityQualityBinding: Binding<DictationPerformance> {
        Binding(get: { self.effectivePerformanceProfile },
            set: { self.requestVoiceCapability(.quality($0)) })
    }

    var capabilityLiveTextBinding: Binding<Bool> {
        Binding(get: { self.effectiveStreamingEnabled }, set: { value in
            if value { self.requestVoiceCapability(.liveText) }
            else { self.streamingEnabled = false }
        })
    }

    func selectActiveVoiceModel(_ model: VoiceModelDescriptor) {
        requestVoiceModelSelection(model)
    }

    func requestVoiceModelSelection(_ model: VoiceModelDescriptor) {
        guard model.installState != .unavailable,
            !isVoiceModelInstalled(model)
                || voiceProviders.contains(where: { $0.id == model.providerID && $0.isAvailable })
        else {
            showCapabilityModelManagementAlert()
            return
        }
        let policy = VoiceModelCapabilityPolicy()
        let languages = policy.supportedLanguages(for: model)
        guard let suggestedLanguage = policy.suggestedLanguage(
            for: model, currentLanguage: selectedLanguage
        ) else {
            showCapabilityModelManagementAlert()
            return
        }

        let conflicts = incompatibleActiveCapabilities(model: model, language: suggestedLanguage)
        let isInstalled = isVoiceModelInstalled(model)
        guard !conflicts.isEmpty || !isInstalled else {
            applyVoiceModelSelection(model, language: suggestedLanguage)
            return
        }

        let revision = voiceSelectionRevision
        if autoResolveVoiceModelConflicts, isInstalled {
            applyVoiceModelSelection(model, language: suggestedLanguage)
            return
        }

        let alternatives = languages.contains(selectedLanguage)
            ? suggestedModelsPreservingCurrentCapabilities(from: model, language: suggestedLanguage)
            : []
        guard isVoiceSelectionRevisionCurrent(revision) else { return }
        let presenter = VoiceModelCapabilityPromptPresenter()
        let response = presenter.presentModelSelection(VoiceModelSelectionPromptRequest(
            selectedModel: promptOption(for: model, language: suggestedLanguage),
            originalLanguage: selectedLanguage,
            suggestedLanguage: suggestedLanguage,
            languages: languages,
            conflicts: conflicts,
            alternatives: alternatives.map { promptOption(for: $0, language: suggestedLanguage) },
            language: capabilityAppLanguage))
        guard isVoiceSelectionRevisionCurrent(revision) else { return }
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
        applyOrInstallVoiceModelSelection(
            chosenModel,
            language: language,
            revision: revision,
            shouldAutoResolve: shouldAutoResolve
        )
    }

    private func applyOrInstallVoiceModelSelection(
        _ model: VoiceModelDescriptor,
        language: DictationLanguage,
        revision: UInt64,
        shouldAutoResolve: Bool
    ) {
        guard isVoiceModelInstalled(model) else {
            speechModelController.installVoiceModelForCapability(model) { [weak self] in
                guard let self, self.isVoiceSelectionRevisionCurrent(revision) else { return }
                self.saveAutoResolveChoice(shouldAutoResolve)
                self.applyVoiceModelSelection(model, language: language)
            }
            return
        }
        saveAutoResolveChoice(shouldAutoResolve)
        applyVoiceModelSelection(model, language: language)
    }

    func requestVoiceCapability(_ choice: VoiceModelCapabilityChoice) {
        guard let source = activeVoiceModel ?? selectedVoiceModel else {
            applyVoiceCapability(choice, model: nil)
            return
        }
        if supportsCapability(choice) {
            applyVoiceCapability(choice, model: nil)
            return
        }

        let policy = VoiceModelCapabilityPolicy()
        let revision = voiceSelectionRevision
        let usableCatalog = voiceModels.filter { model in
            let installed = policy.isInstalled(model, files: installedVoiceModelFileNames)
            return !installed || voiceProviders.contains {
                $0.id == model.providerID && $0.isAvailable
            }
        }
        let suggestions = policy.suggestedModels(
            for: choice,
            currentModel: source,
            currentLanguage: choice.requiredLanguage(current: selectedLanguage),
            catalog: usableCatalog,
            installedFiles: installedVoiceModelFileNames
        )
        guard !suggestions.isEmpty else {
            showCapabilityModelManagementAlert()
            return
        }
        if autoResolveVoiceModelConflicts,
            let installedSuggestion = policy.bestInstalledSuggestion(
                for: choice,
                currentModel: source,
                currentLanguage: choice.requiredLanguage(current: selectedLanguage),
                catalog: usableCatalog,
                installedFiles: installedVoiceModelFileNames
            ) {
            applyVoiceCapability(choice, model: installedSuggestion)
            return
        }

        let installedSuggestions = suggestions.filter(isVoiceModelInstalled)
        let modelOptions = installedSuggestions.isEmpty ? suggestions : installedSuggestions
        let presenter = VoiceModelCapabilityPromptPresenter()
        let response = presenter.presentCapabilityChange(VoiceCapabilityChangePromptRequest(
            options: modelOptions.map { model in
                VoiceModelPromptOption(
                    model: model,
                    isInstalled: isVoiceModelInstalled(model),
                    pausedCapabilities: incompatibleActiveCapabilities(
                        model: model,
                        language: choice.requiredLanguage(current: selectedLanguage)))
            },
            language: capabilityAppLanguage))
        guard isVoiceSelectionRevisionCurrent(revision) else { return }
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
        applyOrInstallCapabilityChoice(
            choice,
            model: selectedModel,
            revision: revision,
            sourceID: source.id,
            shouldAutoResolve: shouldAutoResolve
        )
    }

    func resetVoiceModelCapabilityHints() {
        autoResolveVoiceModelConflicts = false
    }

    private func applyOrInstallCapabilityChoice(
        _ choice: VoiceModelCapabilityChoice,
        model: VoiceModelDescriptor,
        revision: UInt64,
        sourceID: String,
        shouldAutoResolve: Bool
    ) {
        guard isVoiceModelInstalled(model) else {
            speechModelController.installVoiceModelForCapability(model) { [weak self] in
                guard let self,
                    self.isVoiceSelectionRevisionCurrent(revision),
                    self.activeVoiceModel?.id == sourceID else { return }
                self.saveAutoResolveChoice(shouldAutoResolve)
                self.applyVoiceCapability(choice, model: model)
            }
            return
        }
        saveAutoResolveChoice(shouldAutoResolve)
        applyVoiceCapability(choice, model: model)
    }

    private func applyVoiceModelSelection(
        _ model: VoiceModelDescriptor,
        language: DictationLanguage
    ) {
        let previousLanguage = selectedLanguage
        let hadOverride = selectedLanguageVoiceOverride != nil
        setSelectedVoiceModel(model)
        guard selectedVoiceModelID == model.id else { return }
        if selectedLanguage != language { selectedLanguage = language }
        if shouldUpdateVoiceModelLanguageOverride(
            previousLanguage: previousLanguage,
            selectedLanguage: selectedLanguage,
            hadOverride: hadOverride
        ) {
            voiceLanguageOverrides.removeAll { $0.languageCode == previousLanguage.rawValue }
            if VoiceModelCapabilityPolicy().supports(language: selectedLanguage, model: model) {
                voiceLanguageOverrides.append(VoiceLanguageOverride(
                    languageCode: selectedLanguage.rawValue, modelID: model.id))
            }
            speechModelController.sanitizeSpeechModelSelections()
        }
    }

    private func incompatibleActiveCapabilities(
        model: VoiceModelDescriptor,
        language: DictationLanguage
    ) -> [String] {
        let policy = VoiceModelCapabilityPolicy()
        var conflicts: [String] = []
        if !policy.supports(language: language, model: model) {
            conflicts.append(capabilityText("Eingabesprache", "Input language"))
        }
        if translationOutputMode == .english,
            !policy.supports(.translation(.english), model: model, currentLanguage: language) {
            conflicts.append(capabilityText("Übersetzung", "Translation"))
        }
        if streamingEnabled && !policy.supports(.liveText, model: model, currentLanguage: language) {
            conflicts.append(capabilityText("Live-Text", "Live text"))
        }
        if performanceProfile != .auto,
            !policy.supports(.quality(performanceProfile), model: model, currentLanguage: language) {
            conflicts.append(capabilityText("Qualitätsprofil", "Quality profile"))
        }
        return conflicts
    }

    private func suggestedModelsPreservingCurrentCapabilities(
        from selectedModel: VoiceModelDescriptor,
        language: DictationLanguage
    ) -> [VoiceModelDescriptor] {
        var choices: [VoiceModelCapabilityChoice] = []
        if translationOutputMode == .english { choices.append(.translation(.english)) }
        if streamingEnabled { choices.append(.liveText) }
        if performanceProfile != .auto { choices.append(.quality(performanceProfile)) }

        let policy = VoiceModelCapabilityPolicy()
        let catalog = voiceModels.filter { model in
            !isVoiceModelInstalled(model)
                || voiceProviders.contains { $0.id == model.providerID && $0.isAvailable }
        }
        let suggestions = policy.suggestedModels(
            preserving: choices,
            currentModel: selectedModel,
            currentLanguage: language,
            catalog: catalog,
            installedFiles: installedVoiceModelFileNames
        )
        let installed = suggestions.filter(isVoiceModelInstalled)
        return installed.isEmpty ? suggestions : installed
    }

    private func saveAutoResolveChoice(_ shouldAutoResolve: Bool) {
        if shouldAutoResolve { autoResolveVoiceModelConflicts = true }
    }

    private func applyVoiceCapability(
        _ choice: VoiceModelCapabilityChoice,
        model: VoiceModelDescriptor?
    ) {
        let currentLanguage = selectedLanguage
        if let model {
            let affectedLanguage = choice.requiredLanguage(current: currentLanguage)
            let hadOverride = affectedLanguage != .auto && voiceLanguageOverrides.contains {
                $0.languageCode == affectedLanguage.rawValue
            }
            setSelectedVoiceModel(model)
            guard selectedVoiceModelID == model.id else { return }
            if affectedLanguage != .auto {
                voiceLanguageOverrides.removeAll { $0.languageCode == affectedLanguage.rawValue }
                switch choice {
                case .language:
                    break
                default:
                    if hadOverride {
                        voiceLanguageOverrides.append(VoiceLanguageOverride(
                            languageCode: affectedLanguage.rawValue, modelID: model.id))
                    }
                }
            }
        }
        switch choice {
        case .language(let language):
            selectedLanguage = language
        case .translation(let mode):
            translationOutputMode = mode
        case .liveText:
            streamingEnabled = true
            appendAudit("mode.toggle streamingEnabled=true")
            appendDiagnostic("Live-Einfügen aktiviert. Der Wechsel gilt ab dem nächsten Diktat.")
        case .quality(let profile):
            performanceProfile = profile
        }
    }

    private func showCapabilityModelManagementAlert() {
        if VoiceModelCapabilityPromptPresenter().presentModelManagement(language: capabilityAppLanguage) {
            selectedSettingsTab = .speech
            openSettingsWindow()
        }
    }

    private func promptOption(
        for model: VoiceModelDescriptor,
        language: DictationLanguage
    ) -> VoiceModelPromptOption {
        VoiceModelPromptOption(
            model: model,
            isInstalled: isVoiceModelInstalled(model),
            pausedCapabilities: incompatibleActiveCapabilities(model: model, language: language))
    }

    private func capabilityText(_ german: String, _ english: String) -> String {
        capabilityAppLanguage.text(german, english)
    }

    private var capabilityAppLanguage: AppLanguage {
        let raw = UserDefaults.standard.string(forKey: "wispr.uiLanguage") ?? AppLanguage.system.rawValue
        return AppLanguage(rawValue: raw) ?? .system
    }
}

func shouldUpdateVoiceModelLanguageOverride(
    previousLanguage: DictationLanguage,
    selectedLanguage: DictationLanguage,
    hadOverride: Bool
) -> Bool {
    hadOverride && previousLanguage != .auto && previousLanguage == selectedLanguage
}
