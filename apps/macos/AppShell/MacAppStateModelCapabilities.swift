import ASRCore
import SwiftUI

extension MacAppState {
    var activeVoiceModel: VoiceModelDescriptor? {
        speechModelController.activeVoiceModel
    }

    func supportsCapability(_ choice: VoiceModelCapabilityChoice) -> Bool {
        speechModelController.supportsCapability(choice)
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
        voiceModelSelectionCoordinator.requestModelSelection(model)
    }

    func requestVoiceCapability(_ choice: VoiceModelCapabilityChoice) {
        voiceModelSelectionCoordinator.requestCapability(choice)
    }

    func resetVoiceModelCapabilityHints() {
        autoResolveVoiceModelConflicts = false
    }

    private var voiceModelSelectionCoordinator: VoiceModelSelectionCoordinator {
        VoiceModelSelectionCoordinator(
            currentContext: { [weak self] in self?.voiceModelSelectionContext },
            isRevisionCurrent: { [weak self] revision in
                self?.isVoiceSelectionRevisionCurrent(revision) ?? false
            },
            isModelInstalled: { [weak self] model in
                self?.isVoiceModelInstalled(model) ?? false
            },
            installModel: { [weak self] model, completion in
                self?.speechModelController.installVoiceModelForCapability(model, onInstalled: completion)
            },
            applyModelSelection: { [weak self] model, language in
                self?.applyVoiceModelSelection(model, language: language)
            },
            applyCapability: { [weak self] choice, model in
                self?.applyVoiceCapability(choice, model: model)
            },
            saveAutoResolveChoice: { [weak self] enabled in
                self?.saveAutoResolveChoice(enabled)
            },
            presentModelSelection: { request in
                VoiceModelCapabilityPromptPresenter().presentModelSelection(request)
            },
            presentCapabilityChange: { request in
                VoiceModelCapabilityPromptPresenter().presentCapabilityChange(request)
            },
            showModelManagement: { [weak self] language in
                guard let self,
                    VoiceModelCapabilityPromptPresenter().presentModelManagement(language: language)
                else { return }
                self.selectedSettingsTab = .speech
                self.openSettingsWindow()
            }
        )
    }

    private var voiceModelSelectionContext: VoiceModelSelectionContext {
        VoiceModelSelectionContext(
            voiceSelectionRevision: voiceSelectionRevision,
            activeVoiceModel: activeVoiceModel,
            selectedVoiceModel: selectedVoiceModel,
            selectedLanguage: selectedLanguage,
            voiceLanguageOverrides: voiceLanguageOverrides,
            voiceModels: voiceModels,
            voiceProviders: voiceProviders,
            installedVoiceModelFileNames: installedVoiceModelFileNames,
            autoResolveVoiceModelConflicts: autoResolveVoiceModelConflicts,
            translationOutputMode: translationOutputMode,
            streamingEnabled: streamingEnabled,
            performanceProfile: performanceProfile,
            appLanguage: capabilityAppLanguage
        )
    }

    private var capabilityAppLanguage: AppLanguage {
        let raw = UserDefaults.standard.string(forKey: "wispr.uiLanguage") ?? AppLanguage.system.rawValue
        return AppLanguage(rawValue: raw) ?? .system
    }

    private func saveAutoResolveChoice(_ shouldAutoResolve: Bool) {
        if shouldAutoResolve { autoResolveVoiceModelConflicts = true }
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
        if let updatedOverrides = VoiceModelCapabilityPolicy().languageOverridesAfterModelSelection(
            previousLanguage: previousLanguage,
            selectedLanguage: selectedLanguage,
            hadOverride: hadOverride,
            selectedModel: model,
            currentOverrides: voiceLanguageOverrides
        ) {
            voiceLanguageOverrides = updatedOverrides
            speechModelController.sanitizeSpeechModelSelections()
        }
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
            if let updatedOverrides = VoiceModelCapabilityPolicy().languageOverridesAfterCapabilitySelection(
                choice: choice,
                currentLanguage: currentLanguage,
                hadOverride: hadOverride,
                selectedModel: model,
                currentOverrides: voiceLanguageOverrides
            ) {
                voiceLanguageOverrides = updatedOverrides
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
}
