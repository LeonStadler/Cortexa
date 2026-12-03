import Foundation

struct MacAppSettingsEffectsOperations {
    let persistStringPreference: (String, String) -> Void
    let setVoiceModelActiveDuration: (VoiceModelActiveDuration) -> Void
    let pruneHistory: () -> Void
    let setAudioRetentionPolicy: (AudioRetentionPolicy) -> Void
}

/// Applies the non-presentation effects of settings after a value changes.
@MainActor
struct MacAppSettingsEffectsCoordinator {
    private let operations: MacAppSettingsEffectsOperations

    init(operations: MacAppSettingsEffectsOperations) {
        self.operations = operations
    }

    func voiceModelActiveDurationDidChange(
        from oldValue: VoiceModelActiveDuration,
        to newValue: VoiceModelActiveDuration
    ) {
        guard oldValue != newValue else { return }
        operations.persistStringPreference(
            newValue.rawValue,
            MacAppPreferencesStore.Keys.voiceModelActiveDuration)
        operations.setVoiceModelActiveDuration(newValue)
    }

    func historyRetentionPolicyDidChange(
        from oldValue: HistoryRetentionPolicy,
        to newValue: HistoryRetentionPolicy
    ) {
        guard oldValue != newValue else { return }
        operations.persistStringPreference(
            newValue.rawValue,
            MacAppPreferencesStore.Keys.historyRetentionPolicy)
        operations.pruneHistory()
    }

    func audioRetentionPolicyDidChange(
        from oldValue: AudioRetentionPolicy,
        to newValue: AudioRetentionPolicy
    ) {
        guard oldValue != newValue else { return }
        operations.persistStringPreference(
            newValue.rawValue,
            MacAppPreferencesStore.Keys.audioRetentionPolicy)
        operations.setAudioRetentionPolicy(newValue)
    }
}
