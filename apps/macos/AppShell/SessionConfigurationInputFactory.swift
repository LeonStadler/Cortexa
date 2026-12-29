import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import SnippetCore

/// A point-in-time copy of the user-visible settings used to start one dictation.
struct SessionConfigurationSettingsSnapshot {
    let streamingEnabled: Bool
    let selectedLanguage: DictationLanguage
    let translationOutputMode: TranslationOutputMode
    let performanceProfile: DictationPerformance
    let selectedVoiceProviderID: String
    let selectedVoiceModelID: String
    let voiceLanguageOverrides: [VoiceLanguageOverride]
    let voiceModels: [VoiceModelDescriptor]
    let installedVoiceModelFileNames: Set<String>
    let liveRewriteScope: LiveRewriteScope
    let snippetRules: [SnippetRule]
    let finalResultDeliveryMode: FinalResultDeliveryMode
    let clipboardFallbackWhenNoTarget: Bool
    let simulateKeypresses: Bool
    let restoreClipboardAfterPaste: Bool
    let autoSendAfterPaste: Bool
    let muteMusicWhileDictating: Bool
    let dictionaryTerms: [DictionaryTerm]
    let contextAwarenessMode: ContextAwarenessMode
    let aiProcessing: AIProcessingConfiguration
    let audioProcessing: AudioProcessingConfiguration
    let soundFeedback: SoundFeedbackConfiguration
}

/// Builds the immutable per-start input consumed by `SessionConfigurationBuilder`.
@MainActor
struct SessionConfigurationInputFactory {
    func make(
        from settings: SessionConfigurationSettingsSnapshot,
        focusedContextText: (Int) -> String?,
        dictionaryHintPrompt: () -> String?
    ) -> SessionConfigurationInput {
        let liveContextText = settings.contextAwarenessMode.appliesToLive
            ? focusedContextText(220)
            : nil
        let finalContextText = settings.contextAwarenessMode.appliesToFinal
            ? focusedContextText(600)
            : nil

        return SessionConfigurationInput(
            streamingEnabled: settings.streamingEnabled,
            selectedLanguage: settings.selectedLanguage,
            translationOutputMode: settings.translationOutputMode,
            performanceProfile: settings.performanceProfile,
            selectedVoiceProviderID: settings.selectedVoiceProviderID,
            selectedVoiceModelID: settings.selectedVoiceModelID,
            voiceLanguageOverrides: settings.voiceLanguageOverrides,
            voiceModels: settings.voiceModels,
            installedVoiceModelFileNames: settings.installedVoiceModelFileNames,
            liveRewriteScope: settings.liveRewriteScope,
            snippetRules: settings.snippetRules,
            finalResultDeliveryMode: settings.finalResultDeliveryMode,
            clipboardFallbackWhenNoTarget: settings.clipboardFallbackWhenNoTarget,
            simulateKeypresses: settings.simulateKeypresses,
            restoreClipboardAfterPaste: settings.restoreClipboardAfterPaste,
            autoSendAfterPaste: settings.autoSendAfterPaste,
            muteMusicWhileDictating: settings.muteMusicWhileDictating,
            asrInitialPrompt: dictionaryHintPrompt(),
            dictionaryTerms: settings.dictionaryTerms.map(\.term),
            liveContextText: liveContextText,
            finalContextText: finalContextText,
            aiProcessing: settings.aiProcessing,
            audioProcessing: settings.audioProcessing,
            soundFeedback: settings.soundFeedback
        )
    }
}
