import ASRCore
import XCTest
@testable import AppShellSupport

@MainActor
final class AppStartupCoordinatorTests: XCTestCase {
    func testStartupPreservesMaintenanceRecoveryAndLifecycleOrder() {
        let recorder = StartupStepRecorder()
        let coordinator = makeCoordinator(recorder: recorder)

        coordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .sevenDays,
            selectedModelRuntime: .whisperCpp,
            onboardingIsComplete: true,
            voiceModelActiveDuration: .fiveMinutes,
            mode: .standard))

        XCTAssertEqual(recorder.steps, [
            "load-snippets",
            "load-dictionary",
            "maintenance:sevenDays",
            "diagnostic",
            "load-history",
            "refresh-recoverable",
            "capabilities",
            "ai:initial-load",
            "updater",
            "duration:fiveMinutes",
            "prepare-runtime",
            "prepare-model-if-available",
            "observe-controllers",
            "refresh-permissions",
            "permission-stabilization",
            "schedule-permission-refresh",
            "activation-policy",
            "launch-on-login",
            "app-lifecycle"
        ])
    }

    func testModelPreparationUsesSelectedRuntimeAndOnboardingState() {
        let unknownModelRecorder = StartupStepRecorder()
        let unknownModelCoordinator = makeCoordinator(recorder: unknownModelRecorder)
        unknownModelCoordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .immediately,
            selectedModelRuntime: .unregistered,
            onboardingIsComplete: false,
            voiceModelActiveDuration: .oneMinute,
            mode: .isolatedTest))

        XCTAssertFalse(unknownModelRecorder.steps.contains("prepare-runtime"))
        XCTAssertFalse(unknownModelRecorder.steps.contains("prepare-model-if-available"))

        let fluidModelRecorder = StartupStepRecorder()
        let fluidModelCoordinator = makeCoordinator(recorder: fluidModelRecorder)
        fluidModelCoordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .immediately,
            selectedModelRuntime: .fluidAudio,
            onboardingIsComplete: true,
            voiceModelActiveDuration: .oneMinute,
            mode: .isolatedTest))

        XCTAssertFalse(fluidModelRecorder.steps.contains("prepare-runtime"))
        XCTAssertFalse(fluidModelRecorder.steps.contains("prepare-model-if-available"))
    }

    func testIsolatedTestStartupLoadsStateButSkipsSystemHooks() {
        let recorder = StartupStepRecorder()
        let coordinator = makeCoordinator(recorder: recorder)

        coordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .thirtyDays,
            selectedModelRuntime: .nemoSpeech,
            onboardingIsComplete: true,
            voiceModelActiveDuration: .forever,
            mode: .isolatedTest))

        XCTAssertTrue(recorder.steps.contains("load-history"))
        XCTAssertTrue(recorder.steps.contains("refresh-recoverable"))
        XCTAssertEqual(Array(recorder.steps.suffix(3)), [
            "observe-controllers",
            "refresh-permissions",
            "permission-stabilization"
        ])
        XCTAssertFalse(recorder.steps.contains("schedule-permission-refresh"))
        XCTAssertFalse(recorder.steps.contains("activation-policy"))
        XCTAssertFalse(recorder.steps.contains("launch-on-login"))
        XCTAssertFalse(recorder.steps.contains("app-lifecycle"))
    }

    private func makeCoordinator(recorder: StartupStepRecorder) -> AppStartupCoordinator {
        let data = AppStartupDataOperations(
            loadSnippets: { recorder.record("load-snippets") },
            loadDictionary: { recorder.record("load-dictionary") },
            performMaintenance: { policy in
                recorder.record("maintenance:\(policy.rawValue)")
                return AppStartupMaintenanceReport(
                    events: [.pendingDeletionsCompleted(count: 1)])
            },
            appendDiagnostic: { _ in recorder.record("diagnostic") },
            loadHistory: { recorder.record("load-history") },
            refreshRecoverableDictations: { recorder.record("refresh-recoverable") },
            updateCapabilitySummary: { recorder.record("capabilities") },
            rebuildAIProcessingStack: { recorder.record("ai:\($0)") },
            updateUpdaterState: { recorder.record("updater") })
        let runtime = AppStartupRuntimeOperations(
            setVoiceModelActiveDuration: { recorder.record("duration:\($0.rawValue)") },
            prepareRuntime: { recorder.record("prepare-runtime") },
            prepareRuntimeIfModelAvailable: { recorder.record("prepare-model-if-available") })
        let lifecycle = AppStartupLifecycleOperations(
            installControllerObservations: { recorder.record("observe-controllers") },
            refreshPermissionStates: { recorder.record("refresh-permissions") },
            beginPermissionLaunchStabilization: { recorder.record("permission-stabilization") },
            schedulePermissionRefresh: { recorder.record("schedule-permission-refresh") },
            applyActivationPolicy: { recorder.record("activation-policy") },
            syncLaunchOnLogin: { recorder.record("launch-on-login") },
            startAppLifecycle: { recorder.record("app-lifecycle") })
        return AppStartupCoordinator(operations: AppStartupOperations(
            data: data,
            runtime: runtime,
            lifecycle: lifecycle))
    }
}

@MainActor
private final class StartupStepRecorder {
    private(set) var steps: [String] = []

    func record(_ step: String) {
        steps.append(step)
    }
}
