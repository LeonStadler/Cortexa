import Foundation

struct MacAppSettingsEffectsOperations {
    let persistStringPreference: (String, String) -> Void
    let setVoiceModelActiveDuration: (VoiceModelActiveDuration) -> Void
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

}
