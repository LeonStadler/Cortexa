#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class AppLifecycleSettingsControllerTests: XCTestCase {
    func testInitializationIsEffectFreeAndSettersPersistBeforeApplyingEffects() {
        let suiteName = "AppLifecycleSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let initialSettings = AppLifecycleSettingsSnapshot(
            showInDock: false,
            launchOnLoginEnabled: false,
            automaticallyCheckForUpdates: false)
        let effects = RecordingAppLifecycleSettingsEffects(userDefaults: userDefaults)
        let controller = AppLifecycleSettingsController(
            initialSettings: initialSettings,
            preferencesStore: preferencesStore)
        controller.connect(effects: effects)

        XCTAssertEqual(effects.events, [])
        XCTAssertEqual(controller.settings, initialSettings)

        effects.activationPolicyResult = true
        controller.setShowInDock(true)
        controller.setLaunchOnLoginEnabled(true)
        controller.setAutomaticallyCheckForUpdates(true)

        XCTAssertEqual(
            effects.events,
            ["dock:true:persisted", "reopen-settings", "login:true:persisted", "updates:true:persisted"])
        XCTAssertEqual(
            controller.settings,
            AppLifecycleSettingsSnapshot(
                showInDock: true,
                launchOnLoginEnabled: true,
                automaticallyCheckForUpdates: true))
    }

    func testFailedDockPolicyStillPersistsButDoesNotReopenSettings() {
        let suiteName = "AppLifecycleSettingsControllerTests.dock-failure.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let effects = RecordingAppLifecycleSettingsEffects(userDefaults: userDefaults)
        effects.activationPolicyResult = false
        let controller = AppLifecycleSettingsController(
            initialSettings: AppLifecycleSettingsSnapshot(
                showInDock: true,
                launchOnLoginEnabled: false,
                automaticallyCheckForUpdates: false),
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults))
        controller.connect(effects: effects)

        controller.setShowInDock(false)

        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.showInDock) as? Bool,
            false)
        XCTAssertEqual(effects.events, ["dock:false:persisted"])
    }
}

@MainActor
private final class RecordingAppLifecycleSettingsEffects: AppLifecycleSettingsEffecting {
    let userDefaults: UserDefaults
    var activationPolicyResult = true
    var events: [String] = []

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
    }

    func applyActivationPolicy(showInDock: Bool) -> Bool {
        let persisted = userDefaults.object(forKey: MacAppPreferencesStore.Keys.showInDock) as? Bool
        events.append("dock:\(showInDock):\(persisted == showInDock ? "persisted" : "missing")")
        return activationPolicyResult
    }

    func scheduleSettingsReopenAfterDockPolicyChange() {
        events.append("reopen-settings")
    }

    func syncLaunchOnLogin(isEnabled: Bool) {
        let persisted = userDefaults.object(forKey: MacAppPreferencesStore.Keys.launchOnLoginEnabled) as? Bool
        events.append("login:\(isEnabled):\(persisted == isEnabled ? "persisted" : "missing")")
    }

    func syncAutomaticUpdateChecks(_ enabled: Bool) {
        let persisted = userDefaults.object(forKey: MacAppPreferencesStore.Keys.automaticallyCheckForUpdates) as? Bool
        events.append("updates:\(enabled):\(persisted == enabled ? "persisted" : "missing")")
    }
}
#endif
