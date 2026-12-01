#if canImport(XCTest)
import AIProcessingCore
import Foundation
import XCTest
@testable import AppShellSupport

final class MacAppPreferencesStoreTests: XCTestCase {
    func testStoreOwnsPreferenceWritesAndNilRemovesOptionalValues() {
        let defaultsName = "MacAppPreferencesStoreTests.save.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let store = MacAppPreferencesStore(userDefaults: userDefaults)

        store.save(false, forKey: MacAppPreferencesStore.Keys.streamingEnabled)
        store.save("model-id", forKey: MacAppPreferencesStore.Keys.selectedAIModelID)

        XCTAssertFalse(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.streamingEnabled))
        XCTAssertEqual(userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedAIModelID), "model-id")

        store.save(nil, forKey: MacAppPreferencesStore.Keys.selectedAIModelID)

        XCTAssertNil(userDefaults.object(forKey: MacAppPreferencesStore.Keys.selectedAIModelID))
    }

    func testLoadInitialStateUsesPersistedValues() {
        let defaultsName = "MacAppPreferencesStoreTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }

        userDefaults.set(false, forKey: "wispr.settings.streamingEnabled")
        userDefaults.set(DictationLanguage.english.rawValue, forKey: "wispr.settings.selectedLanguage")
        userDefaults.set(
            FinalResultDeliveryMode.clipboardOnly.rawValue,
            forKey: "wispr.settings.finalResultDeliveryMode"
        )
        userDefaults.set(true, forKey: "wispr.settings.aiProcessingEnabled")
        userDefaults.set(false, forKey: "wispr.settings.launchOnLoginEnabled")
        userDefaults.set(false, forKey: "wispr.settings.automaticallyCheckForUpdates")
        userDefaults.set(true, forKey: "wispr.settings.autoResolveVoiceModelConflicts")
        userDefaults.set("test-model", forKey: "wispr.settings.selectedAIModelID")
        userDefaults.set(85.0, forKey: "wispr.settings.soundEffectsVolume")
        userDefaults.set(AudioRetentionPolicy.thirtyDays.rawValue, forKey: "wispr.settings.audioRetentionPolicy")
        userDefaults.set(
            try? JSONEncoder().encode([
                AIRemoteProviderConfiguration.template(for: .ollama)
            ]),
            forKey: "wispr.settings.ai.remoteProviders"
        )

        let snapshot = MacAppPreferencesStore(userDefaults: userDefaults).loadInitialState(
            currentLaunchOnLoginEnabled: true
        )

        XCTAssertFalse(snapshot.streamingEnabled)
        XCTAssertEqual(snapshot.selectedLanguage, .english)
        XCTAssertEqual(snapshot.finalResultDeliveryMode, .clipboardOnly)
        XCTAssertTrue(snapshot.aiProcessingEnabled)
        XCTAssertFalse(snapshot.launchOnLoginEnabled)
        XCTAssertFalse(snapshot.automaticallyCheckForUpdates)
        XCTAssertTrue(snapshot.autoResolveVoiceModelConflicts)
        XCTAssertEqual(snapshot.selectedAIModelID, "test-model")
        XCTAssertEqual(snapshot.soundEffectsVolume, 85)
        XCTAssertEqual(snapshot.audioRetentionPolicy, .thirtyDays)
        XCTAssertEqual(snapshot.remoteProviders.count, 1)
        XCTAssertEqual(snapshot.selectedRemoteProviderID, snapshot.remoteProviders.first?.id)
    }

    func testLoadInitialStateFallsBackToCurrentLaunchOnLoginValueWhenUnset() {
        let defaultsName = "MacAppPreferencesStoreTests.launch.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }

        let snapshot = MacAppPreferencesStore(userDefaults: userDefaults).loadInitialState(
            currentLaunchOnLoginEnabled: true
        )

        XCTAssertTrue(snapshot.launchOnLoginEnabled)
        XCTAssertTrue(snapshot.automaticallyCheckForUpdates)
        XCTAssertEqual(snapshot.selectedLanguage, .german)
        XCTAssertEqual(snapshot.translationOutputMode, .original)
        XCTAssertFalse(snapshot.autoResolveVoiceModelConflicts)
        XCTAssertEqual(snapshot.audioRetentionPolicy, .immediately)
    }

    func testVoiceModelActiveDurationLoadsCanonicalPersistedKey() {
        let defaultsName = "MacAppPreferencesStoreTests.voiceDuration.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }

        userDefaults.set(
            VoiceModelActiveDuration.fifteenMinutes.rawValue,
            forKey: MacAppPreferencesStore.Keys.voiceModelActiveDuration
        )

        let snapshot = MacAppPreferencesStore(userDefaults: userDefaults).loadInitialState(
            currentLaunchOnLoginEnabled: false
        )

        XCTAssertEqual(snapshot.voiceModelActiveDuration, .fifteenMinutes)
    }

    func testVoiceModelActiveDurationLoadsLegacyPreferenceWhenCanonicalKeyIsUnset() {
        let defaultsName = "MacAppPreferencesStoreTests.legacyVoiceDuration.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }

        userDefaults.set(
            VoiceModelActiveDuration.fiveMinutes.rawValue,
            forKey: MacAppPreferencesStore.Keys.legacyVoiceModelActiveDuration
        )

        let snapshot = MacAppPreferencesStore(userDefaults: userDefaults).loadInitialState(
            currentLaunchOnLoginEnabled: false
        )

        XCTAssertEqual(snapshot.voiceModelActiveDuration, .fiveMinutes)
    }
}
#endif
