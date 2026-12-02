import AIProcessingCore
import Foundation
import JobPersistence

/// Immutable, session-scoped inputs shared by engine setup and durable job creation.
/// Focused-field context remains transient inside `options` and is never copied into the snapshot.
struct EffectiveDictationAttempt {
    let sessionID: UUID
    let options: DictationStartOptions
    let runtimeMode: DictationMode
    let speechConfiguration: SpeechEngineConfigurationResult
    let configurationSnapshot: DictationConfigurationSnapshot
}

struct EffectiveDictationAttemptFactory {
    func make(
        runtimeMode: DictationMode,
        speechConfiguration: SpeechEngineConfigurationResult,
        modelRevision: String?,
        aiModel: AIModelDescriptor?
    ) -> EffectiveDictationAttempt {
        let resolution = speechConfiguration.resolvedModel
        let options = resolution.options
        let descriptor = resolution.artifact.modelDescriptor
        let snapshot = DictationConfigurationSnapshotFactory().make(
            from: DictationConfigurationSnapshotInput(
                selectedVoiceProviderID: options.selectedVoiceProviderID,
                selectedVoiceModelID: options.selectedVoiceModelID,
                voiceModel: descriptor,
                modelRevision: modelRevision,
                languageCode: options.language.rawValue,
                asrConfig: speechConfiguration.asrConfiguration,
                audioProcessing: options.audioProcessing,
                snippetRules: options.snippetRules,
                dictionaryTerms: options.dictionaryTerms,
                aiProcessing: options.aiProcessing,
                aiModel: aiModel,
                asrPrompt: options.asrInitialPrompt))
        return EffectiveDictationAttempt(
            sessionID: resolution.sessionID,
            options: options,
            runtimeMode: runtimeMode,
            speechConfiguration: speechConfiguration,
            configurationSnapshot: snapshot)
    }
}
