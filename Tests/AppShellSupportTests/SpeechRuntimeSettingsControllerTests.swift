import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class SpeechRuntimeSettingsControllerTests: XCTestCase {
    func testChangedDurationPublishesPersistsAndUpdatesRuntimeInOrder() {
        let suiteName = "SpeechRuntimeSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        var controller: SpeechRuntimeSettingsController?
        var events: [VoiceModelActiveDuration] = []
        let settingsController = SpeechRuntimeSettingsController(
            voiceModelActiveDuration: .oneMinute,
            preferencesStore: preferencesStore,
            setVoiceModelActiveDuration: { duration in
                XCTAssertEqual(controller?.voiceModelActiveDuration, duration)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.voiceModelActiveDuration),
                    duration.rawValue)
                events.append(duration)
            })
        controller = settingsController
        var publicationCount = 0
        let observation = settingsController.objectWillChange.sink { _ in publicationCount += 1 }
        defer { observation.cancel() }

        settingsController.setVoiceModelActiveDuration(.fiveMinutes)
        settingsController.setVoiceModelActiveDuration(.fiveMinutes)

        XCTAssertEqual(settingsController.voiceModelActiveDuration, .fiveMinutes)
        XCTAssertEqual(events, [.fiveMinutes])
        XCTAssertEqual(publicationCount, 1)
    }

    func testInitializationHasNoPersistenceOrRuntimeEffects() {
        let suiteName = "SpeechRuntimeSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        var runtimeEffects: [VoiceModelActiveDuration] = []

        let settingsController = SpeechRuntimeSettingsController(
            voiceModelActiveDuration: .oneMinute,
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults),
            setVoiceModelActiveDuration: { runtimeEffects.append($0) })

        XCTAssertEqual(settingsController.voiceModelActiveDuration, .oneMinute)
        XCTAssertNil(userDefaults.string(forKey: MacAppPreferencesStore.Keys.voiceModelActiveDuration))
        XCTAssertTrue(runtimeEffects.isEmpty)
    }
}
