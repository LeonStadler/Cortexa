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

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: TextDeliverySettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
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
