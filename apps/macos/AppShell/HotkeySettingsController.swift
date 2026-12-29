import Combine
import Foundation

struct HotkeySettingsSnapshot: Equatable {
    var selectedHotkey: HotkeyBinding
    var toggleShortcutEnabled: Bool
    var holdToDictateEnabled: Bool
    var holdShortcut: HotkeyBinding
    var cancelShortcutEnabled: Bool
    var cancelShortcut: HotkeyBinding
    var modeSwitchShortcutEnabled: Bool
    var modeSwitchShortcut: HotkeyBinding
}

extension HotkeySettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            selectedHotkey: preferences.selectedHotkey,
            toggleShortcutEnabled: preferences.toggleShortcutEnabled,
            holdToDictateEnabled: preferences.holdToDictateEnabled,
            holdShortcut: preferences.holdShortcut,
            cancelShortcutEnabled: preferences.cancelShortcutEnabled,
            cancelShortcut: preferences.cancelShortcut,
            modeSwitchShortcutEnabled: preferences.modeSwitchShortcutEnabled,
            modeSwitchShortcut: preferences.modeSwitchShortcut)
    }
}

@MainActor
final class HotkeySettingsController: ObservableObject {
    @Published private(set) var settings: HotkeySettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore
    private var onRegistrationRequested: (HotkeySettingsSnapshot) -> Void

    init(
        initialSettings: HotkeySettingsSnapshot,
        preferencesStore: MacAppPreferencesStore,
        onRegistrationRequested: @escaping (HotkeySettingsSnapshot) -> Void
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
        self.onRegistrationRequested = onRegistrationRequested
    }

    func setRegistrationHandler(_ handler: @escaping (HotkeySettingsSnapshot) -> Void) {
        onRegistrationRequested = handler
    }

    func setSelectedHotkey(_ value: HotkeyBinding) {
        settings.selectedHotkey = value
        preferencesStore.save(value.rawValue, forKey: MacAppPreferencesStore.Keys.selectedHotkey)
        onRegistrationRequested(settings)
    }

    func setToggleShortcutEnabled(_ value: Bool) {
        settings.toggleShortcutEnabled = value
        preferencesStore.save(value, forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled)
        onRegistrationRequested(settings)
    }

    func setHoldToDictateEnabled(_ value: Bool) {
        settings.holdToDictateEnabled = value
        preferencesStore.save(value, forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled)
        onRegistrationRequested(settings)
    }

    func setHoldShortcut(_ value: HotkeyBinding) {
        settings.holdShortcut = value
        preferencesStore.save(value.rawValue, forKey: MacAppPreferencesStore.Keys.holdShortcut)
        onRegistrationRequested(settings)
    }

    func setCancelShortcutEnabled(_ value: Bool) {
        settings.cancelShortcutEnabled = value
        preferencesStore.save(value, forKey: MacAppPreferencesStore.Keys.cancelShortcutEnabled)
        onRegistrationRequested(settings)
    }

    func setCancelShortcut(_ value: HotkeyBinding) {
        settings.cancelShortcut = value
        preferencesStore.save(value.rawValue, forKey: MacAppPreferencesStore.Keys.cancelShortcut)
        onRegistrationRequested(settings)
    }

    func setModeSwitchShortcutEnabled(_ value: Bool) {
        settings.modeSwitchShortcutEnabled = value
        preferencesStore.save(value, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcutEnabled)
        onRegistrationRequested(settings)
    }

    func setModeSwitchShortcut(_ value: HotkeyBinding) {
        settings.modeSwitchShortcut = value
        preferencesStore.save(value.rawValue, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcut)
        onRegistrationRequested(settings)
    }
}
