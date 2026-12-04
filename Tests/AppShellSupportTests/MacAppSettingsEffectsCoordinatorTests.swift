import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class MacAppSettingsEffectsCoordinatorTests: XCTestCase {
    func testChangedSettingsPersistAndApplyEachExpectedEffectOnce() {
        let probe = MacAppSettingsEffectsProbe()
        let coordinator = makeCoordinator(probe: probe)

        coordinator.voiceModelActiveDurationDidChange(from: .oneMinute, to: .fiveMinutes)

        XCTAssertEqual(probe.events, [
            .persist("fiveMinutes", MacAppPreferencesStore.Keys.voiceModelActiveDuration),
            .voiceModelActiveDuration(.fiveMinutes),
        ])
    }

    func testUnchangedSettingsAndCoordinatorInitializationHaveNoEffects() {
        let probe = MacAppSettingsEffectsProbe()
        let coordinator = makeCoordinator(probe: probe)

        XCTAssertTrue(probe.events.isEmpty)
        coordinator.voiceModelActiveDurationDidChange(from: .oneMinute, to: .oneMinute)

        XCTAssertTrue(probe.events.isEmpty)
    }

    private func makeCoordinator(
        probe: MacAppSettingsEffectsProbe
    ) -> MacAppSettingsEffectsCoordinator {
        MacAppSettingsEffectsCoordinator(
            operations: MacAppSettingsEffectsOperations(
                persistStringPreference: { value, key in probe.events.append(.persist(value, key)) },
                setVoiceModelActiveDuration: { probe.events.append(.voiceModelActiveDuration($0)) }))
    }
}

@MainActor
private final class MacAppSettingsEffectsProbe {
    var events: [MacAppSettingsEffectsEvent] = []
}

private enum MacAppSettingsEffectsEvent: Equatable {
    case persist(String, String)
    case voiceModelActiveDuration(VoiceModelActiveDuration)
}
