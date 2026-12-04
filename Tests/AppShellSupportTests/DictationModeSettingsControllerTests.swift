import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class DictationModeSettingsControllerTests: XCTestCase {
    func testModeSettingsPersistChangedValuesAndSkipNoOpWrites() {
        let suiteName = "DictationModeSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let controller = DictationModeSettingsController(
            initialSettings: DictationModeSettingsSnapshot(
                streamingEnabled: true,
                translationOutputMode: .original,
                performanceProfile: .auto,
                autoResolveVoiceModelConflicts: false,
                muteMusicWhileDictating: false),
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults))
        var publicationCount = 0
        let observation = controller.objectWillChange.sink { _ in publicationCount += 1 }
        defer { observation.cancel() }

        controller.setStreamingEnabled(false)
        controller.setTranslationOutputMode(.english)
        controller.setPerformanceProfile(.fast)
        controller.setAutoResolveVoiceModelConflicts(true)
        controller.setAutoResolveVoiceModelConflicts(true)
        controller.setMuteMusicWhileDictating(true)
        controller.setMuteMusicWhileDictating(true)

        XCTAssertEqual(controller.settings, DictationModeSettingsSnapshot(
            streamingEnabled: false,
            translationOutputMode: .english,
            performanceProfile: .fast,
            autoResolveVoiceModelConflicts: true,
            muteMusicWhileDictating: true))
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.streamingEnabled) as? Bool, false)
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.translationOutputMode),
            TranslationOutputMode.english.rawValue)
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.performanceProfile),
            DictationPerformance.fast.rawValue)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.autoResolveVoiceModelConflicts) as? Bool,
            true)
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.muteMusicWhileDictating) as? Bool, true)
        XCTAssertEqual(publicationCount, 5)
    }

    func testMuteMusicSettingLoadsExistingPreference() {
        let suiteName = "DictationModeSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.muteMusicWhileDictating)
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let preferences = preferencesStore.loadInitialState(currentLaunchOnLoginEnabled: false)

        let settings = DictationModeSettingsSnapshot(preferences: preferences)

        XCTAssertTrue(settings.muteMusicWhileDictating)
    }
}
