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
}
