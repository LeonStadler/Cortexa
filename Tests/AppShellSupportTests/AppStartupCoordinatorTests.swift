import ASRCore
import XCTest
@testable import AppShellSupport

@MainActor
final class AppStartupCoordinatorTests: XCTestCase {
    func testStartupPreservesMaintenanceRecoveryAndLifecycleOrder() async {
        let recorder = StartupStepRecorder()
        let coordinator = makeCoordinator(recorder: recorder)

        await coordinator.start(configuration: AppStartupConfiguration(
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
            "app-lifecycle",
            "load-history",
            "refresh-recoverable"
        ])
    }

    func testModelPreparationUsesSelectedRuntimeAndOnboardingState() async {
        let unknownModelRecorder = StartupStepRecorder()
        let unknownModelCoordinator = makeCoordinator(recorder: unknownModelRecorder)
        await unknownModelCoordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .immediately,
            selectedModelRuntime: .unregistered,
            onboardingIsComplete: false,
            voiceModelActiveDuration: .oneMinute,
            mode: .isolatedTest))

        XCTAssertFalse(unknownModelRecorder.steps.contains("prepare-runtime"))
        XCTAssertFalse(unknownModelRecorder.steps.contains("prepare-model-if-available"))

        let fluidModelRecorder = StartupStepRecorder()
        let fluidModelCoordinator = makeCoordinator(recorder: fluidModelRecorder)
        await fluidModelCoordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .immediately,
            selectedModelRuntime: .fluidAudio,
            onboardingIsComplete: true,
            voiceModelActiveDuration: .oneMinute,
            mode: .isolatedTest))

        XCTAssertFalse(fluidModelRecorder.steps.contains("prepare-runtime"))
        XCTAssertFalse(fluidModelRecorder.steps.contains("prepare-model-if-available"))
    }

    func testIsolatedTestStartupLoadsStateButSkipsSystemHooks() async {
        let recorder = StartupStepRecorder()
        let coordinator = makeCoordinator(recorder: recorder)

        await coordinator.start(configuration: AppStartupConfiguration(
            audioRetentionPolicy: .thirtyDays,
            selectedModelRuntime: .nemoSpeech,
            onboardingIsComplete: true,
            voiceModelActiveDuration: .forever,
            mode: .isolatedTest))

        XCTAssertTrue(recorder.steps.contains("load-history"))
        XCTAssertTrue(recorder.steps.contains("refresh-recoverable"))
        XCTAssertEqual(Array(recorder.steps.suffix(5)), [
            "observe-controllers",
            "refresh-permissions",
            "permission-stabilization",
            "load-history",
            "refresh-recoverable"
        ])
        XCTAssertFalse(recorder.steps.contains("schedule-permission-refresh"))
        XCTAssertFalse(recorder.steps.contains("activation-policy"))
        XCTAssertFalse(recorder.steps.contains("launch-on-login"))
        XCTAssertFalse(recorder.steps.contains("app-lifecycle"))
    }

    func testStartupWaitsForAsyncHistoryBeforeLoadingRecovery() async {
        let recorder = StartupStepRecorder()
        let pause = StartupHistoryPause()
        let coordinator = makeCoordinator(recorder: recorder, historyPause: pause)
        let startup = Task { @MainActor in
            await coordinator.start(configuration: AppStartupConfiguration(
                audioRetentionPolicy: .forever,
                selectedModelRuntime: .unregistered,
                onboardingIsComplete: false,
                voiceModelActiveDuration: .forever,
                mode: .isolatedTest))
        }

        await pause.waitUntilStarted()
        XCTAssertTrue(recorder.steps.contains("capabilities"))
        XCTAssertTrue(recorder.steps.contains("ai:initial-load"))
        XCTAssertTrue(recorder.steps.contains("observe-controllers"))
        XCTAssertTrue(recorder.steps.contains("refresh-permissions"))
        XCTAssertFalse(recorder.steps.contains("refresh-recoverable"))
        await pause.resume()
        await startup.value

        let historyIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "load-history"))
        let recoveryIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "refresh-recoverable"))
        XCTAssertLessThan(historyIndex, recoveryIndex)
    }

    func testStartupMaintenanceYieldsMainActorAndStillPrecedesRuntimeAndHistory() async {
        let recorder = StartupStepRecorder()
        let pause = StartupMaintenancePause()
        let coordinator = makeCoordinator(recorder: recorder, maintenancePause: pause)
        let startup = Task { @MainActor in
            await coordinator.start(configuration: AppStartupConfiguration(
                audioRetentionPolicy: .sevenDays,
                selectedModelRuntime: .unregistered,
                onboardingIsComplete: false,
                voiceModelActiveDuration: .oneMinute,
                mode: .isolatedTest))
        }

        await pause.waitUntilStarted()
        recorder.record("main-actor-heartbeat")
        XCTAssertFalse(recorder.steps.contains("capabilities"))
        XCTAssertFalse(recorder.steps.contains("load-history"))
        await pause.resume()
        await startup.value

        let heartbeatIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "main-actor-heartbeat"))
        let maintenanceIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "maintenance:sevenDays"))
        let runtimeIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "capabilities"))
        let historyIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "load-history"))
        XCTAssertLessThan(heartbeatIndex, maintenanceIndex)
        XCTAssertLessThan(maintenanceIndex, runtimeIndex)
        XCTAssertLessThan(runtimeIndex, historyIndex)
    }

    func testStartupAwaitsRecoveryAfterHistoryAndIndependentWork() async {
        let recorder = StartupStepRecorder()
        let pause = StartupRecoveryPause()
        let coordinator = makeCoordinator(recorder: recorder, recoveryPause: pause)
        let startup = Task { @MainActor in
            await coordinator.start(configuration: AppStartupConfiguration(
                audioRetentionPolicy: .forever,
                selectedModelRuntime: .unregistered,
                onboardingIsComplete: false,
                voiceModelActiveDuration: .forever,
                mode: .isolatedTest))
        }

        await pause.waitUntilStarted()
        XCTAssertTrue(recorder.steps.contains("load-history"))
        XCTAssertTrue(recorder.steps.contains("refresh-recoverable"))
        XCTAssertTrue(recorder.steps.contains("observe-controllers"))
        XCTAssertTrue(recorder.steps.contains("refresh-permissions"))
        let historyIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "load-history"))
        let recoveryIndex = try! XCTUnwrap(recorder.steps.firstIndex(of: "refresh-recoverable"))
        XCTAssertLessThan(historyIndex, recoveryIndex)
        await pause.resume()
        await startup.value
    }

    private func makeCoordinator(
        recorder: StartupStepRecorder,
        maintenancePause: StartupMaintenancePause? = nil,
        historyPause: StartupHistoryPause? = nil,
        recoveryPause: StartupRecoveryPause? = nil
    ) -> AppStartupCoordinator {
        let data = AppStartupDataOperations(
            loadSnippets: { recorder.record("load-snippets") },
            loadDictionary: { recorder.record("load-dictionary") },
            performMaintenance: { policy in
                if let maintenancePause {
                    await maintenancePause.wait()
                }
                recorder.record("maintenance:\(policy.rawValue)")
                return AppStartupMaintenanceReport(
                    events: [.pendingDeletionsCompleted(count: 1)])
            },
            appendDiagnostic: { _ in recorder.record("diagnostic") },
            loadHistory: {
                recorder.record("load-history")
                if let historyPause { await historyPause.wait() }
            },
            refreshRecoverableDictations: {
                recorder.record("refresh-recoverable")
                if let recoveryPause { await recoveryPause.wait() }
            },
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

private actor StartupRecoveryPause {
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var resumeWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        startedWaiter?.resume()
        startedWaiter = nil
        await withCheckedContinuation { continuation in
            resumeWaiter = continuation
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startedWaiter = continuation
        }
    }

    func resume() {
        resumeWaiter?.resume()
        resumeWaiter = nil
    }
}

private actor StartupHistoryPause {
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var resumeWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        startedWaiter?.resume()
        startedWaiter = nil
        await withCheckedContinuation { continuation in
            resumeWaiter = continuation
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startedWaiter = continuation
        }
    }

    func resume() {
        resumeWaiter?.resume()
        resumeWaiter = nil
    }
}

private actor StartupMaintenancePause {
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var resumeWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        startedWaiter?.resume()
        startedWaiter = nil
        await withCheckedContinuation { continuation in
            resumeWaiter = continuation
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startedWaiter = continuation
        }
    }

    func resume() {
        resumeWaiter?.resume()
        resumeWaiter = nil
    }
}

@MainActor
private final class StartupStepRecorder {
    private(set) var steps: [String] = []

    func record(_ step: String) {
        steps.append(step)
    }
}
