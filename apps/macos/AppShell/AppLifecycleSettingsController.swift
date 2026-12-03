import Combine
import Foundation

struct AppLifecycleSettingsSnapshot: Equatable {
    var showInDock: Bool
    var launchOnLoginEnabled: Bool
    var automaticallyCheckForUpdates: Bool
}

extension AppLifecycleSettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            showInDock: preferences.showInDock,
            launchOnLoginEnabled: preferences.launchOnLoginEnabled,
            automaticallyCheckForUpdates: preferences.automaticallyCheckForUpdates)
    }
}

@MainActor
protocol AppLifecycleSettingsEffecting: AnyObject {
    func applyActivationPolicy(showInDock: Bool) -> Bool
    func scheduleSettingsReopenAfterDockPolicyChange()
    func syncLaunchOnLogin(isEnabled: Bool)
    func syncAutomaticUpdateChecks(_ enabled: Bool)
}

extension MacAppStateLifecyclePolicyFacade: AppLifecycleSettingsEffecting {}

@MainActor
final class AppLifecycleSettingsController: ObservableObject {
    @Published private(set) var settings: AppLifecycleSettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore
    private var effects: AppLifecycleSettingsEffecting?

    init(
        initialSettings: AppLifecycleSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
    }

    func connect(effects: AppLifecycleSettingsEffecting) {
        self.effects = effects
    }

    func setShowInDock(_ enabled: Bool) {
        settings.showInDock = enabled
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.showInDock)
        guard let effects else { preconditionFailure("App lifecycle effects must be connected before settings change.") }
        if effects.applyActivationPolicy(showInDock: enabled) {
            effects.scheduleSettingsReopenAfterDockPolicyChange()
        }
    }

    func setLaunchOnLoginEnabled(_ enabled: Bool) {
        settings.launchOnLoginEnabled = enabled
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.launchOnLoginEnabled)
        guard let effects else { preconditionFailure("App lifecycle effects must be connected before settings change.") }
        effects.syncLaunchOnLogin(isEnabled: enabled)
    }

    func setAutomaticallyCheckForUpdates(_ enabled: Bool) {
        settings.automaticallyCheckForUpdates = enabled
        preferencesStore.save(enabled, forKey: MacAppPreferencesStore.Keys.automaticallyCheckForUpdates)
        guard let effects else { preconditionFailure("App lifecycle effects must be connected before settings change.") }
        effects.syncAutomaticUpdateChecks(enabled)
    }
}
