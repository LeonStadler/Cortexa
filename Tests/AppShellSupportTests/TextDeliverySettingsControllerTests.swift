#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class TextDeliverySettingsControllerTests: XCTestCase {
    func testControllerLoadsExistingDeliveryPreferencesAndUsesEstablishedDefaults() {
        let defaultsName = "TextDeliverySettingsControllerTests.initial.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        userDefaults.set(
            FinalResultDeliveryMode.clipboardOnly.rawValue,
            forKey: MacAppPreferencesStore.Keys.finalResultDeliveryMode)
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.clipboardFallbackWhenNoTarget)
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.simulateKeypresses)
        userDefaults.set(false, forKey: MacAppPreferencesStore.Keys.restoreClipboardAfterPaste)
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.autoSendAfterPaste)

        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let controller = TextDeliverySettingsController(
            initialSettings: TextDeliverySettingsSnapshot(
                preferences: preferencesStore.loadInitialState(currentLaunchOnLoginEnabled: false)),
            preferencesStore: preferencesStore)

        XCTAssertEqual(
            controller.settings,
            TextDeliverySettingsSnapshot(
                finalResultDeliveryMode: .clipboardOnly,
                clipboardFallbackWhenNoTarget: true,
                simulateKeypresses: true,
                restoreClipboardAfterPaste: false,
                autoSendAfterPaste: true))
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.finalResultDeliveryMode),
            FinalResultDeliveryMode.clipboardOnly.rawValue)

        let defaultsSuiteName = "TextDeliverySettingsControllerTests.defaults.\(UUID().uuidString)"
        let defaultUserDefaults = UserDefaults(suiteName: defaultsSuiteName)!
        defer { defaultUserDefaults.removePersistentDomain(forName: defaultsSuiteName) }
        let defaultPreferences = MacAppPreferencesStore(userDefaults: defaultUserDefaults)
            .loadInitialState(currentLaunchOnLoginEnabled: false)
        XCTAssertEqual(
            TextDeliverySettingsSnapshot(preferences: defaultPreferences),
            TextDeliverySettingsSnapshot(
                finalResultDeliveryMode: .insert,
                clipboardFallbackWhenNoTarget: false,
                simulateKeypresses: false,
                restoreClipboardAfterPaste: false,
                autoSendAfterPaste: false))
    }

    func testEachSetterWritesItsEstablishedPreferenceKeyImmediately() {
        let defaultsName = "TextDeliverySettingsControllerTests.setters.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let controller = TextDeliverySettingsController(
            initialSettings: TextDeliverySettingsSnapshot(
                finalResultDeliveryMode: .insert,
                clipboardFallbackWhenNoTarget: false,
                simulateKeypresses: false,
                restoreClipboardAfterPaste: false,
                autoSendAfterPaste: false),
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults))

        controller.setFinalResultDeliveryMode(.clipboardOnly)
        controller.setClipboardFallbackWhenNoTarget(true)
        controller.setSimulateKeypresses(true)
        controller.setRestoreClipboardAfterPaste(true)
        controller.setAutoSendAfterPaste(true)

        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.finalResultDeliveryMode),
            FinalResultDeliveryMode.clipboardOnly.rawValue)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.clipboardFallbackWhenNoTarget) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.simulateKeypresses) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.restoreClipboardAfterPaste) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.autoSendAfterPaste) as? Bool,
            true)
    }
}
#endif
