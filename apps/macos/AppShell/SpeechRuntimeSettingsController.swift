import Combine
import Foundation

@MainActor
final class SpeechRuntimeSettingsController: ObservableObject {
    @Published private(set) var voiceModelActiveDuration: VoiceModelActiveDuration

    private let preferencesStore: MacAppPreferencesStore
    private let setVoiceModelActiveDuration: (VoiceModelActiveDuration) -> Void

    init(
        voiceModelActiveDuration: VoiceModelActiveDuration,
        preferencesStore: MacAppPreferencesStore,
        setVoiceModelActiveDuration: @escaping (VoiceModelActiveDuration) -> Void
    ) {
        self.voiceModelActiveDuration = voiceModelActiveDuration
        self.preferencesStore = preferencesStore
        self.setVoiceModelActiveDuration = setVoiceModelActiveDuration
    }

    func setVoiceModelActiveDuration(_ duration: VoiceModelActiveDuration) {
        guard voiceModelActiveDuration != duration else { return }
        voiceModelActiveDuration = duration
        preferencesStore.save(
            duration.rawValue,
            forKey: MacAppPreferencesStore.Keys.voiceModelActiveDuration)
        setVoiceModelActiveDuration(duration)
    }
}
