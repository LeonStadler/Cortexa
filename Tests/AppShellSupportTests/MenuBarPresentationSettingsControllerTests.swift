import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class MenuBarPresentationSettingsControllerTests: XCTestCase {
    func testSettingsPersistOnlyChangedValuesAndPublishForAppShellProjection() async {
        let suiteName = "MenuBarPresentationSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let controller = MenuBarPresentationSettingsController(
            initialSettings: MenuBarPresentationSettingsSnapshot(
                showShortcutHints: false,
                compactDesign: false,
                visibleLanguages: ["en"]),
            preferencesStore: preferencesStore)
        var publicationCount = 0
        let observation = controller.objectWillChange.sink { _ in publicationCount += 1 }
        defer { observation.cancel() }

        controller.setShowShortcutHints(true)
        controller.setCompactDesign(true)
        controller.setCompactDesign(true)
        controller.setVisibleLanguages(["de", "invalid"])

        XCTAssertEqual(controller.settings, MenuBarPresentationSettingsSnapshot(
            showShortcutHints: true,
            compactDesign: true,
            visibleLanguages: ["de"]))
        XCTAssertTrue(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.showMenuBarShortcutHints))
        XCTAssertTrue(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.compactMenuBarDesign))
        XCTAssertEqual(userDefaults.array(forKey: MacAppPreferencesStore.Keys.visibleMenuBarLanguages) as? [String], ["de"])
        XCTAssertEqual(publicationCount, 3)
    }

    func testToggleVisibleLanguageKeepsSelectionPolicyInSettingsController() {
        let suiteName = "MenuBarPresentationSettingsControllerTests.toggle.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let controller = MenuBarPresentationSettingsController(
            initialSettings: MenuBarPresentationSettingsSnapshot(
                showShortcutHints: false,
                compactDesign: false,
                visibleLanguages: [DictationLanguage.english.rawValue]),
            preferencesStore: preferencesStore)

        controller.toggleVisibleLanguage(.german)
        XCTAssertEqual(
            controller.settings.visibleLanguages,
            [DictationLanguage.english.rawValue, DictationLanguage.german.rawValue])

        controller.toggleVisibleLanguage(.english)
        XCTAssertEqual(controller.settings.visibleLanguages, [DictationLanguage.german.rawValue])

        controller.toggleVisibleLanguage(.german)
        XCTAssertEqual(
            controller.settings.visibleLanguages,
            DictationLanguage.allCases.filter { $0 != .auto }.map(\.rawValue))

        let languagesBeforeAutoToggle = controller.settings.visibleLanguages
        controller.toggleVisibleLanguage(.auto)
        XCTAssertEqual(controller.settings.visibleLanguages, languagesBeforeAutoToggle)
    }
}
