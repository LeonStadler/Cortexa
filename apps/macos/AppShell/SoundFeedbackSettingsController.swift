import AudioCore
import Combine
import Foundation

struct SoundFeedbackSettingsSnapshot: Equatable {
    var soundEffectsEnabled: Bool
    var soundEffectsVolume: Double
}

extension SoundFeedbackSettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            soundEffectsEnabled: preferences.soundEffectsEnabled,
            soundEffectsVolume: preferences.soundEffectsVolume)
    }

    var configuration: SoundFeedbackConfiguration {
        SoundFeedbackConfiguration(
            enabled: soundEffectsEnabled,
            volume: soundEffectsVolume)
    }
}

@MainActor
final class SoundFeedbackSettingsController: ObservableObject {
    @Published private(set) var settings: SoundFeedbackSettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: SoundFeedbackSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
    }

    var configuration: SoundFeedbackConfiguration {
        settings.configuration
    }

    func setSoundEffectsEnabled(_ enabled: Bool) {
        var updated = settings
        updated.soundEffectsEnabled = enabled
        settings = updated
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.soundEffectsEnabled)
    }

    func setSoundEffectsVolume(_ volume: Double) {
        var updated = settings
        updated.soundEffectsVolume = volume
        settings = updated
        preferencesStore.save(volume, forKey: MacAppPreferencesStore.Keys.soundEffectsVolume)
    }
}
