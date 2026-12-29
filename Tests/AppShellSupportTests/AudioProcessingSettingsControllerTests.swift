#if canImport(XCTest)
import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class AudioProcessingSettingsControllerTests: XCTestCase {
    func testControllerLoadsAudioPreferencesFromExistingPreferenceSnapshot() {
        let defaultsName = "AudioProcessingSettingsControllerTests.initial.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.automaticMicrophoneGainBoost)
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.silenceRemovalEnabled)
        userDefaults.set(false, forKey: MacAppPreferencesStore.Keys.dynamicNormalizationEnabled)
        userDefaults.set(0.7, forKey: MacAppPreferencesStore.Keys.noiseSuppressionLevel)

        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let preferences = preferencesStore.loadInitialState(currentLaunchOnLoginEnabled: false)
        let controller = AudioProcessingSettingsController(
            initialSettings: AudioProcessingSettingsSnapshot(preferences: preferences),
            preferencesStore: preferencesStore)

        XCTAssertTrue(controller.settings.automaticMicrophoneGainBoost)
        XCTAssertTrue(controller.settings.silenceRemovalEnabled)
        XCTAssertFalse(controller.settings.dynamicNormalizationEnabled)
        XCTAssertEqual(controller.settings.noiseSuppressionLevel, 0.7)
        XCTAssertEqual(
            controller.processingConfiguration,
            AudioProcessingConfiguration(
                inputLevelCompensationEnabled: true,
                silenceRemovalEnabled: true,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: Float(0.7)))
    }

    func testSettersPersistExistingKeysAndPreserveEffectiveConfigurationConversion() {
        let defaultsName = "AudioProcessingSettingsControllerTests.setters.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        let controller = AudioProcessingSettingsController(
            initialSettings: AudioProcessingSettingsSnapshot(
                automaticMicrophoneGainBoost: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0.35),
            preferencesStore: preferencesStore)
        let previousConfiguration = controller.processingConfiguration

        controller.setAutomaticMicrophoneGainBoost(true)
        controller.setSilenceRemovalEnabled(true)
        controller.setDynamicNormalizationEnabled(true)
        controller.setNoiseSuppressionLevel(1.4)

        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.automaticMicrophoneGainBoost) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.silenceRemovalEnabled) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.dynamicNormalizationEnabled) as? Bool,
            true)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.noiseSuppressionLevel) as? Double,
            1.4)
        XCTAssertEqual(
            controller.processingConfiguration,
            AudioProcessingConfiguration(
                inputLevelCompensationEnabled: true,
                silenceRemovalEnabled: true,
                dynamicNormalizationEnabled: true,
                noiseSuppressionLevel: 1))
        XCTAssertEqual(previousConfiguration.noiseSuppressionLevel, 0.35)
    }
}
#endif
