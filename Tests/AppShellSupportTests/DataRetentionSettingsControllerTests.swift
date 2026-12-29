import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class DataRetentionSettingsControllerTests: XCTestCase {
    func testRetentionChangesPersistBeforeApplyingEffectsAndPublishUpdatedSettings() {
        let suiteName = "DataRetentionSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        var controller: DataRetentionSettingsController?
        var effects: [String] = []
        let operations = DataRetentionSettingsOperations(
            pruneHistory: {
                XCTAssertEqual(controller?.settings.historyRetentionPolicy, .sevenDays)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.historyRetentionPolicy),
                    HistoryRetentionPolicy.sevenDays.rawValue)
                effects.append("prune")
            },
            setAudioRetentionPolicy: { policy in
                XCTAssertEqual(controller?.settings.audioRetentionPolicy, policy)
                XCTAssertEqual(
                    userDefaults.string(forKey: MacAppPreferencesStore.Keys.audioRetentionPolicy),
                    policy.rawValue)
                effects.append("audio:\(policy.rawValue)")
            })
        let retentionController = DataRetentionSettingsController(
            initialSettings: DataRetentionSettingsSnapshot(
                historyRetentionPolicy: .forever,
                audioRetentionPolicy: .immediately),
            preferencesStore: preferencesStore,
            operations: operations)
        controller = retentionController
        var publicationCount = 0
        let observation = retentionController.objectWillChange.sink { _ in publicationCount += 1 }
        defer { observation.cancel() }

        retentionController.setHistoryRetentionPolicy(.sevenDays)
        retentionController.setHistoryRetentionPolicy(.sevenDays)
        retentionController.setAudioRetentionPolicy(.thirtyDays)
        retentionController.setAudioRetentionPolicy(.thirtyDays)

        XCTAssertEqual(effects, ["prune", "audio:thirtyDays"])
        XCTAssertEqual(retentionController.settings, DataRetentionSettingsSnapshot(
            historyRetentionPolicy: .sevenDays,
            audioRetentionPolicy: .thirtyDays))
        XCTAssertEqual(publicationCount, 2)
    }

    func testInitialSettingsReflectExistingPreferences() {
        let suiteName = "DataRetentionSettingsControllerTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(HistoryRetentionPolicy.thirtyDays.rawValue,
                         forKey: MacAppPreferencesStore.Keys.historyRetentionPolicy)
        userDefaults.set(AudioRetentionPolicy.sevenDays.rawValue,
                         forKey: MacAppPreferencesStore.Keys.audioRetentionPolicy)
        let preferences = MacAppPreferencesStore(userDefaults: userDefaults)
            .loadInitialState(currentLaunchOnLoginEnabled: false)

        XCTAssertEqual(DataRetentionSettingsSnapshot(preferences: preferences), DataRetentionSettingsSnapshot(
            historyRetentionPolicy: .thirtyDays,
            audioRetentionPolicy: .sevenDays))
    }
}
