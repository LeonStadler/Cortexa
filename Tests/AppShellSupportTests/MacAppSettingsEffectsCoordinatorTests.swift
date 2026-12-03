import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class MacAppSettingsEffectsCoordinatorTests: XCTestCase {
    func testChangedSettingsPersistAndApplyEachExpectedEffectOnce() {
        let probe = MacAppSettingsEffectsProbe()
        let coordinator = makeCoordinator(probe: probe)

        coordinator.voiceModelActiveDurationDidChange(from: .oneMinute, to: .fiveMinutes)
        coordinator.historyRetentionPolicyDidChange(from: .sevenDays, to: .thirtyDays)
        coordinator.audioRetentionPolicyDidChange(from: .immediately, to: .sevenDays)

        XCTAssertEqual(probe.events, [
            .persist("fiveMinutes", MacAppPreferencesStore.Keys.voiceModelActiveDuration),
            .voiceModelActiveDuration(.fiveMinutes),
            .persist("thirtyDays", MacAppPreferencesStore.Keys.historyRetentionPolicy),
            .pruneHistory,
            .persist("sevenDays", MacAppPreferencesStore.Keys.audioRetentionPolicy),
            .audioRetentionPolicy(.sevenDays),
        ])
    }

    func testUnchangedSettingsAndCoordinatorInitializationHaveNoEffects() {
        let probe = MacAppSettingsEffectsProbe()
        let coordinator = makeCoordinator(probe: probe)

        XCTAssertTrue(probe.events.isEmpty)
        coordinator.voiceModelActiveDurationDidChange(from: .oneMinute, to: .oneMinute)
        coordinator.historyRetentionPolicyDidChange(from: .forever, to: .forever)
        coordinator.audioRetentionPolicyDidChange(from: .immediately, to: .immediately)

        XCTAssertTrue(probe.events.isEmpty)
    }

    private func makeCoordinator(
        probe: MacAppSettingsEffectsProbe
    ) -> MacAppSettingsEffectsCoordinator {
        MacAppSettingsEffectsCoordinator(
            operations: MacAppSettingsEffectsOperations(
                persistStringPreference: { value, key in probe.events.append(.persist(value, key)) },
                setVoiceModelActiveDuration: { probe.events.append(.voiceModelActiveDuration($0)) },
                pruneHistory: { probe.events.append(.pruneHistory) },
                setAudioRetentionPolicy: { probe.events.append(.audioRetentionPolicy($0)) }))
    }
}

@MainActor
private final class MacAppSettingsEffectsProbe {
    var events: [MacAppSettingsEffectsEvent] = []
}

private enum MacAppSettingsEffectsEvent: Equatable {
    case persist(String, String)
    case voiceModelActiveDuration(VoiceModelActiveDuration)
    case pruneHistory
    case audioRetentionPolicy(AudioRetentionPolicy)
}
