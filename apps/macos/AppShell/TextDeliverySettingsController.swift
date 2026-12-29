import Combine
import Foundation

struct TextDeliverySettingsSnapshot: Equatable {
    var finalResultDeliveryMode: FinalResultDeliveryMode
    var clipboardFallbackWhenNoTarget: Bool
    var simulateKeypresses: Bool
    var restoreClipboardAfterPaste: Bool
    var autoSendAfterPaste: Bool
}

extension TextDeliverySettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            finalResultDeliveryMode: preferences.finalResultDeliveryMode,
            clipboardFallbackWhenNoTarget: preferences.clipboardFallbackWhenNoTarget,
            simulateKeypresses: preferences.simulateKeypresses,
            restoreClipboardAfterPaste: preferences.restoreClipboardAfterPaste,
            autoSendAfterPaste: preferences.autoSendAfterPaste)
    }
}

@MainActor
final class TextDeliverySettingsController: ObservableObject {
    @Published private(set) var settings: TextDeliverySettingsSnapshot

    @Published private(set) var targetPreferences: TextTargetPreferences
    @Published private(set) var targetShortcut: HotkeyBinding

    var activeTargetShortcut: HotkeyBinding? {
        targetPreferences.live == .shortcut || targetPreferences.finalize == .shortcut
            ? targetShortcut : nil
    }

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: TextDeliverySettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
        targetPreferences = preferencesStore.targetPreferences()
        targetShortcut = preferencesStore.targetBindingShortcut()
    }

    func setTargetPreferences(_ value: TextTargetPreferences) {
        targetPreferences = value
        preferencesStore.save(value.live.rawValue, forKey: MacAppPreferencesStore.Keys.liveTextTarget)
        preferencesStore.save(value.finalize.rawValue, forKey: MacAppPreferencesStore.Keys.finalTextTarget)
        preferencesStore.save(value.resumeAfterFocusLoss, forKey: MacAppPreferencesStore.Keys.resumeAfterFocusLoss)
    }

    func setTargetShortcut(_ value: HotkeyBinding) {
        targetShortcut = value
        preferencesStore.save(value.rawValue, forKey: MacAppPreferencesStore.Keys.bindTargetShortcut)
    }

    func setFinalResultDeliveryMode(_ mode: FinalResultDeliveryMode) {
        settings.finalResultDeliveryMode = mode
        preferencesStore.save(mode.rawValue, forKey: MacAppPreferencesStore.Keys.finalResultDeliveryMode)
    }

    func setClipboardFallbackWhenNoTarget(_ enabled: Bool) {
        settings.clipboardFallbackWhenNoTarget = enabled
        preferencesStore.save(
            enabled,
            forKey: MacAppPreferencesStore.Keys.clipboardFallbackWhenNoTarget)
    }

    func setSimulateKeypresses(_ enabled: Bool) {
        settings.simulateKeypresses = enabled
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.simulateKeypresses)
    }

    func setRestoreClipboardAfterPaste(_ enabled: Bool) {
        settings.restoreClipboardAfterPaste = enabled
        preferencesStore.save(
            enabled,
            forKey: MacAppPreferencesStore.Keys.restoreClipboardAfterPaste)
    }

    func setAutoSendAfterPaste(_ enabled: Bool) {
        settings.autoSendAfterPaste = enabled
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.autoSendAfterPaste)
    }
}

extension MacAppState {
    var textTargetPreferences: TextTargetPreferences {
        get { textDeliverySettingsController.targetPreferences }
        set {
            let previous = textDeliverySettingsController.activeTargetShortcut
            textDeliverySettingsController.setTargetPreferences(newValue)
            if previous != textDeliverySettingsController.activeTargetShortcut {
                registerSelectedHotkey(force: true)
            }
        }
    }

    var targetBindingShortcut: HotkeyBinding {
        get { textDeliverySettingsController.targetShortcut }
        set {
            textDeliverySettingsController.setTargetShortcut(newValue)
            registerSelectedHotkey(force: true)
        }
    }
}
