#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class HotkeySettingsControllerTests: XCTestCase {
    func testSnapshotUsesLoadedPreferenceValuesWithoutRequestingRegistration() {
        let defaultsName = "HotkeySettingsControllerTests.initial.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        userDefaults.set(HotkeyBinding.optionShiftSpace.rawValue,
                         forKey: MacAppPreferencesStore.Keys.selectedHotkey)
        userDefaults.set(false, forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled)
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled)
        userDefaults.set(HotkeyBinding.optionSpace.rawValue,
                         forKey: MacAppPreferencesStore.Keys.holdShortcut)

        let preferences = MacAppPreferencesStore(userDefaults: userDefaults).loadInitialState(
            currentLaunchOnLoginEnabled: false)
        var registrationRequests: [HotkeySettingsSnapshot] = []
        let controller = HotkeySettingsController(
            initialSettings: HotkeySettingsSnapshot(preferences: preferences),
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults),
            onRegistrationRequested: { registrationRequests.append($0) })

        XCTAssertEqual(controller.settings.selectedHotkey, .optionShiftSpace)
        XCTAssertFalse(controller.settings.toggleShortcutEnabled)
        XCTAssertTrue(controller.settings.holdToDictateEnabled)
        XCTAssertEqual(controller.settings.holdShortcut, .optionSpace)
        XCTAssertTrue(registrationRequests.isEmpty)
    }

    func testEverySetterPersistsBeforeRequestingOneRegistrationSnapshot() {
        let defaultsName = "HotkeySettingsControllerTests.setters.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let initialSettings = makeSettings()
        persist(initialSettings, using: preferencesStore)
        var registrationRequests: [HotkeySettingsSnapshot] = []
        let controller = HotkeySettingsController(
            initialSettings: initialSettings,
            preferencesStore: preferencesStore,
            onRegistrationRequested: { snapshot in
                registrationRequests.append(snapshot)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedHotkey),
                    snapshot.selectedHotkey.rawValue)
                XCTAssertEqual(
                    userDefaults.object(forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled) as? Bool,
                    snapshot.toggleShortcutEnabled)
                XCTAssertEqual(
                    userDefaults.object(forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled) as? Bool,
                    snapshot.holdToDictateEnabled)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.holdShortcut),
                    snapshot.holdShortcut.rawValue)
                XCTAssertEqual(
                    userDefaults.object(forKey: MacAppPreferencesStore.Keys.cancelShortcutEnabled) as? Bool,
                    snapshot.cancelShortcutEnabled)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.cancelShortcut),
                    snapshot.cancelShortcut.rawValue)
                XCTAssertEqual(
                    userDefaults.object(forKey: MacAppPreferencesStore.Keys.modeSwitchShortcutEnabled) as? Bool,
                    snapshot.modeSwitchShortcutEnabled)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.modeSwitchShortcut),
                    snapshot.modeSwitchShortcut.rawValue)
            })

        controller.setSelectedHotkey(.optionShiftSpace)
        XCTAssertEqual(registrationRequests.count, 1)
        controller.setToggleShortcutEnabled(false)
        XCTAssertEqual(registrationRequests.count, 2)
        controller.setHoldToDictateEnabled(true)
        XCTAssertEqual(registrationRequests.count, 3)
        controller.setHoldShortcut(.optionSpace)
        XCTAssertEqual(registrationRequests.count, 4)
        controller.setCancelShortcutEnabled(true)
        XCTAssertEqual(registrationRequests.count, 5)
        controller.setCancelShortcut(HotkeyBinding(keyCode: 36, carbonModifiers: 524288))
        XCTAssertEqual(registrationRequests.count, 6)
        controller.setModeSwitchShortcutEnabled(true)
        XCTAssertEqual(registrationRequests.count, 7)
        controller.setModeSwitchShortcut(HotkeyBinding(keyCode: 46, carbonModifiers: 524288))

        XCTAssertEqual(registrationRequests.count, 8)
        XCTAssertEqual(registrationRequests.last, controller.settings)
        XCTAssertEqual(userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedHotkey),
                       HotkeyBinding.optionShiftSpace.rawValue)
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled) as? Bool,
                       false)
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled) as? Bool,
                       true)
        XCTAssertEqual(userDefaults.string(forKey: MacAppPreferencesStore.Keys.holdShortcut),
                       HotkeyBinding.optionSpace.rawValue)
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.cancelShortcutEnabled) as? Bool,
                       true)
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.modeSwitchShortcutEnabled) as? Bool,
                       true)
    }

    private func makeSettings() -> HotkeySettingsSnapshot {
        HotkeySettingsSnapshot(
            selectedHotkey: .optionSpace,
            toggleShortcutEnabled: true,
            holdToDictateEnabled: false,
            holdShortcut: .optionShiftSpace,
            cancelShortcutEnabled: false,
            cancelShortcut: HotkeyBinding(keyCode: 53, carbonModifiers: 524288),
            modeSwitchShortcutEnabled: false,
            modeSwitchShortcut: HotkeyBinding(keyCode: 46, carbonModifiers: 655360))
    }

    private func persist(
        _ settings: HotkeySettingsSnapshot,
        using preferencesStore: MacAppPreferencesStore
    ) {
        preferencesStore.save(settings.selectedHotkey.rawValue, forKey: MacAppPreferencesStore.Keys.selectedHotkey)
        preferencesStore.save(settings.toggleShortcutEnabled, forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled)
        preferencesStore.save(settings.holdToDictateEnabled, forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled)
        preferencesStore.save(settings.holdShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.holdShortcut)
        preferencesStore.save(settings.cancelShortcutEnabled, forKey: MacAppPreferencesStore.Keys.cancelShortcutEnabled)
        preferencesStore.save(settings.cancelShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.cancelShortcut)
        preferencesStore.save(settings.modeSwitchShortcutEnabled, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcutEnabled)
        preferencesStore.save(settings.modeSwitchShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcut)
    }
}
#endif
