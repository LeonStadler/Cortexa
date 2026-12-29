import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import JobPersistence
import SnippetCore

struct DictationConfigurationSnapshotInput {
    let selectedVoiceProviderID: String
    let selectedVoiceModelID: String
    let voiceModel: VoiceModelDescriptor?
    let modelRevision: String?
    let languageCode: String
    let asrConfig: ASRConfig
    let audioProcessing: AudioProcessingConfiguration
    let snippetRules: [SnippetRule]
    let dictionaryTerms: [String]
    let aiProcessing: AIProcessingConfiguration
    let aiModel: AIModelDescriptor?
    let asrPrompt: String?
}

struct DictationConfigurationSnapshotFactory {
    func make(from input: DictationConfigurationSnapshotInput) -> DictationConfigurationSnapshot {
        let aiOptions = input.aiProcessing
        let whisperDecodingOptions: SnapshotWhisperDecodingOptions?
        if input.voiceModel?.runtime == .whisperCpp {
            let options = input.asrConfig.whisperDecodingOptions
                ?? WhisperDecodingOptions.defaults(for: input.asrConfig.latencyProfile)
            whisperDecodingOptions = SnapshotWhisperDecodingOptions(
                threadCount: options.threadCount,
                beamSize: options.beamSize,
                chunkMilliseconds: options.chunkMilliseconds)
        } else {
            whisperDecodingOptions = nil
        }
        return DictationConfigurationSnapshot(
            snapshotSchemaVersion: 4,
            pipelineVersion: 1,
            modelProviderID: input.voiceModel?.providerID ?? input.selectedVoiceProviderID,
            modelID: input.voiceModel?.id ?? input.selectedVoiceModelID,
            modelRevision: input.modelRevision,
            languageCode: input.languageCode,
            translationEnabled: input.asrConfig.translationMode == .toEnglish,
            preprocessingVersion: 1,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: input.audioProcessing.inputLevelCompensationEnabled,
                silenceRemovalEnabled: input.audioProcessing.silenceRemovalEnabled,
                dynamicNormalizationEnabled: input.audioProcessing.dynamicNormalizationEnabled,
                noiseSuppressionLevel: input.audioProcessing.noiseSuppressionLevel),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: input.asrConfig.latencyProfile.rawValue,
                effectiveThreadCount: 0,
                effectiveBeamSize: 0,
                effectiveChunkMilliseconds: 0,
                maximumRecordingDurationSeconds: input.asrConfig.maximumRecordingDurationSeconds,
                whisperDecodingOptions: whisperDecodingOptions),
            aiProviderID: input.aiModel?.providerID,
            aiModelID: input.aiModel?.id,
            snippetRules: snippets(input.snippetRules),
            dictionaryTerms: input.dictionaryTerms,
            aiOptions: aiSettings(aiOptions),
            asrPrompt: input.asrPrompt)
    }

    func snippets(_ rules: [SnippetRule]) -> [SnapshotSnippetRule] {
        rules.map {
            SnapshotSnippetRule(
                id: $0.id,
                trigger: $0.trigger,
                replacement: $0.replacement,
                caseSensitive: $0.caseSensitive,
                localeIdentifier: $0.localeIdentifier)
        }
    }

    func aiSettings(_ aiOptions: AIProcessingConfiguration) -> SnapshotAIOptions {
        SnapshotAIOptions(
            enabled: aiOptions.enabled,
            applyDuringLiveInsertion: aiOptions.applyDuringLiveInsertion,
            applyToFinalResult: aiOptions.applyToFinalResult,
            revisionGoal: aiOptions.revisionGoal.rawValue,
            formattingMode: aiOptions.formattingMode.rawValue,
            writingStyle: aiOptions.style.rawValue,
            salutation: aiOptions.salutation.rawValue,
            cleanupEnabled: aiOptions.cleanupEnabled,
            cleanupIntensity: aiOptions.cleanupIntensity,
            toneAdjustmentEnabled: aiOptions.toneAdjustmentEnabled,
            salutationAdjustmentEnabled: aiOptions.salutationAdjustmentEnabled,
            formatAdaptationEnabled: aiOptions.formatAdaptationEnabled)
    }
}
