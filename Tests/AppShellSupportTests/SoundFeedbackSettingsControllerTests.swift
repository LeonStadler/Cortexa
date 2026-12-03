#if canImport(XCTest)
import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class SoundFeedbackSettingsControllerTests: XCTestCase {
    func testSettingsPersistRawValuesAndPublishEveryAssignment() {
        let suiteName = "SoundFeedbackSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let controller = SoundFeedbackSettingsController(
            initialSettings: SoundFeedbackSettingsSnapshot(
                soundEffectsEnabled: false,
                soundEffectsVolume: 50),
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults))
        var publicationCount = 0
        let observation = controller.objectWillChange.sink { _ in publicationCount += 1 }
        defer { observation.cancel() }

        controller.setSoundEffectsEnabled(true)
        controller.setSoundEffectsVolume(137.25)
        controller.setSoundEffectsEnabled(true)

        XCTAssertEqual(
            controller.settings,
            SoundFeedbackSettingsSnapshot(soundEffectsEnabled: true, soundEffectsVolume: 137.25))
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.soundEffectsEnabled) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.soundEffectsVolume) as? Double,
            137.25)
        XCTAssertEqual(publicationCount, 3)
        XCTAssertEqual(controller.configuration, SoundFeedbackConfiguration(enabled: true, volume: 137.25))
    }
}
#endif
