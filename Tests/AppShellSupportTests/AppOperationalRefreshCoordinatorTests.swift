#if canImport(XCTest)
import ASRCore
import XCTest
@testable import AppShellSupport

@MainActor
final class AppOperationalRefreshCoordinatorTests: XCTestCase {
    func testRefreshPreservesOrderReasonAndOnboardingRuntimeChoice() {
        let events = RefreshEvents()
        let coordinator = makeCoordinator(events: events)

        coordinator.refresh(
            reason: "app-active",
            selectedModelRuntime: .whisperCpp,
            onboardingIsComplete: true
        )

        XCTAssertEqual(events.values, [
            "hotkey:true", "capabilities", "ai:app-active", "permissions:app-active",
            "prepare-if-available", "updater", "audit:lifecycle.refresh reason=app-active"
        ])
    }

    func testRefreshUsesFullPrepareBeforeOnboardingCompletion() {
        let events = RefreshEvents()
        let coordinator = makeCoordinator(events: events)

        coordinator.refresh(
            reason: "system-wake",
            selectedModelRuntime: nil,
            onboardingIsComplete: false
        )

        XCTAssertTrue(events.values.contains("prepare"))
        XCTAssertFalse(events.values.contains("prepare-if-available"))
        XCTAssertEqual(events.values[2], "ai:system-wake")
        XCTAssertEqual(events.values[3], "permissions:system-wake")
        XCTAssertEqual(events.values.last, "audit:lifecycle.refresh reason=system-wake")
    }

    func testRefreshSkipsWhisperPreparationForManagedSpeechRuntimes() {
        for runtime in [VoiceModelRuntime.fluidAudio, .nemoSpeech] {
            let events = RefreshEvents()
            let coordinator = makeCoordinator(events: events)

            coordinator.refresh(
                reason: "app-active",
                selectedModelRuntime: runtime,
                onboardingIsComplete: true
            )

            XCTAssertFalse(events.values.contains("prepare"), "Unexpected prepare for \\(runtime)")
            XCTAssertFalse(
                events.values.contains("prepare-if-available"),
                "Unexpected warm prepare for \\(runtime)"
            )
            XCTAssertEqual(events.values, [
                "hotkey:true", "capabilities", "ai:app-active", "permissions:app-active",
                "updater", "audit:lifecycle.refresh reason=app-active"
            ])
        }
    }

    private func makeCoordinator(events: RefreshEvents) -> AppOperationalRefreshCoordinator {
        AppOperationalRefreshCoordinator(
            registerSelectedHotkey: { events.values.append("hotkey:\($0)") },
            updateCapabilitySummary: { events.values.append("capabilities") },
            rebuildAIProcessingStack: { events.values.append("ai:\($0)") },
            refreshPermissionsAfterExternalEvent: { events.values.append("permissions:\($0)") },
            prepareRuntime: { events.values.append("prepare") },
            prepareRuntimeIfModelAvailable: { events.values.append("prepare-if-available") },
            updateUpdaterState: { events.values.append("updater") },
            appendAudit: { events.values.append("audit:\($0)") }
        )
    }

    private final class RefreshEvents {
        var values: [String] = []
    }
}
#endif
