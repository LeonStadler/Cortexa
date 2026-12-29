import Combine
import Foundation

struct DictationModeSettingsSnapshot: Equatable {
    var streamingEnabled: Bool
    var translationOutputMode: TranslationOutputMode
    var performanceProfile: DictationPerformance
    var autoResolveVoiceModelConflicts: Bool
    var muteMusicWhileDictating: Bool
}

extension DictationModeSettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            streamingEnabled: preferences.streamingEnabled,
            translationOutputMode: preferences.translationOutputMode,
            performanceProfile: preferences.performanceProfile,
            autoResolveVoiceModelConflicts: preferences.autoResolveVoiceModelConflicts,
            muteMusicWhileDictating: preferences.muteMusicWhileDictating)
    }
}

@MainActor
final class DictationModeSettingsController: ObservableObject {
    @Published private(set) var settings: DictationModeSettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: DictationModeSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
    }

    func setStreamingEnabled(_ enabled: Bool) {
        var updated = settings
        updated.streamingEnabled = enabled
        commit(updated)
    }

    func setTranslationOutputMode(_ mode: TranslationOutputMode) {
        var updated = settings
        updated.translationOutputMode = mode
        commit(updated)
    }

    func setPerformanceProfile(_ profile: DictationPerformance) {
        var updated = settings
        updated.performanceProfile = profile
        commit(updated)
    }

    func setAutoResolveVoiceModelConflicts(_ isEnabled: Bool) {
        var updated = settings
        updated.autoResolveVoiceModelConflicts = isEnabled
        commit(updated)
    }

    func setMuteMusicWhileDictating(_ isEnabled: Bool) {
        var updated = settings
        updated.muteMusicWhileDictating = isEnabled
        commit(updated)
    }

    private func commit(_ updated: DictationModeSettingsSnapshot) {
        let previous = settings
        guard previous != updated else { return }
        settings = updated

        if previous.streamingEnabled != updated.streamingEnabled {
            preferencesStore.save(updated.streamingEnabled, forKey: MacAppPreferencesStore.Keys.streamingEnabled)
        }
        if previous.translationOutputMode != updated.translationOutputMode {
            preferencesStore.save(
                updated.translationOutputMode.rawValue,
                forKey: MacAppPreferencesStore.Keys.translationOutputMode)
        }
        if previous.performanceProfile != updated.performanceProfile {
            preferencesStore.save(
                updated.performanceProfile.rawValue,
                forKey: MacAppPreferencesStore.Keys.performanceProfile)
        }
        if previous.autoResolveVoiceModelConflicts != updated.autoResolveVoiceModelConflicts {
            preferencesStore.save(
                updated.autoResolveVoiceModelConflicts,
                forKey: MacAppPreferencesStore.Keys.autoResolveVoiceModelConflicts)
        }
        if previous.muteMusicWhileDictating != updated.muteMusicWhileDictating {
            preferencesStore.save(
                updated.muteMusicWhileDictating,
                forKey: MacAppPreferencesStore.Keys.muteMusicWhileDictating)
        }
    }
}
