import AudioCore
import Combine
import Foundation

struct AudioProcessingSettingsSnapshot: Equatable {
    var automaticMicrophoneGainBoost: Bool
    var silenceRemovalEnabled: Bool
    var dynamicNormalizationEnabled: Bool
    var noiseSuppressionLevel: Double
}

extension AudioProcessingSettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            automaticMicrophoneGainBoost: preferences.automaticMicrophoneGainBoost,
            silenceRemovalEnabled: preferences.silenceRemovalEnabled,
            dynamicNormalizationEnabled: preferences.dynamicNormalizationEnabled,
            noiseSuppressionLevel: preferences.noiseSuppressionLevel)
    }

    var processingConfiguration: AudioProcessingConfiguration {
        AudioProcessingConfiguration(
            inputLevelCompensationEnabled: automaticMicrophoneGainBoost,
            silenceRemovalEnabled: silenceRemovalEnabled,
            dynamicNormalizationEnabled: dynamicNormalizationEnabled,
            noiseSuppressionLevel: Float(noiseSuppressionLevel))
    }
}

@MainActor
final class AudioProcessingSettingsController: ObservableObject {
    @Published private(set) var settings: AudioProcessingSettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: AudioProcessingSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
    }

    var processingConfiguration: AudioProcessingConfiguration {
        settings.processingConfiguration
    }

    func setAutomaticMicrophoneGainBoost(_ enabled: Bool) {
        settings.automaticMicrophoneGainBoost = enabled
        preferencesStore.save(
            enabled,
            forKey: MacAppPreferencesStore.Keys.automaticMicrophoneGainBoost)
    }

    func setSilenceRemovalEnabled(_ enabled: Bool) {
        settings.silenceRemovalEnabled = enabled
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.silenceRemovalEnabled)
    }

    func setDynamicNormalizationEnabled(_ enabled: Bool) {
        settings.dynamicNormalizationEnabled = enabled
        preferencesStore.save(
            enabled,
            forKey: MacAppPreferencesStore.Keys.dynamicNormalizationEnabled)
    }

    func setNoiseSuppressionLevel(_ level: Double) {
        settings.noiseSuppressionLevel = level
        preferencesStore.save(level, forKey: MacAppPreferencesStore.Keys.noiseSuppressionLevel)
    }
}
