import ASRCore
import CapabilityCore
import Foundation
import XCTest
@testable import AppShellSupport

final class SpeechRuntimePreparationCoordinatorTests: XCTestCase {
    func testInstalledRuntimePreparationCancelsPendingUnloadBeforePreparing() async {
        let fixture = makeFixture()

        await fixture.coordinator.prepareRuntime(statusGeneration: 7)

        XCTAssertEqual(fixture.state.steps, ["cancel-unload", "prepare-runtime"])
        XCTAssertTrue(fixture.state.statusGenerations.isEmpty)
        XCTAssertTrue(fixture.state.diagnostics.isEmpty)
    }

    func testMissingBootstrapModelReportsSkipWithoutLoadingModel() async {
        let fixture = makeFixture(modelExists: false)

        await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: 3)

        XCTAssertEqual(fixture.state.steps, [
            "cancel-unload", "prepare-runtime", "readiness", "model-exists", "diagnostic", "debug"
        ])
        XCTAssertEqual(fixture.state.diagnostics, ["Standard speech model is not installed yet."])
        XCTAssertTrue(fixture.state.statusGenerations.isEmpty)
    }

    func testPrewarmSkipsPreparedPreparingAndActiveRuntime() async {
        for state in [
            SpeechRuntimePreparationState(isPrepared: true, isPreparing: false, hasActiveSession: false),
            SpeechRuntimePreparationState(isPrepared: false, isPreparing: true, hasActiveSession: false),
            SpeechRuntimePreparationState(isPrepared: false, isPreparing: false, hasActiveSession: true)
        ] {
            let fixture = makeFixture(preparationState: state)

            await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: 4)

            XCTAssertEqual(fixture.state.steps, ["cancel-unload", "prepare-runtime", "readiness"])
            XCTAssertTrue(fixture.state.diagnostics.isEmpty)
            XCTAssertTrue(fixture.state.statusGenerations.isEmpty)
        }
    }

    func testPrewarmRepeatsIdleCheckImmediatelyBeforeLoading() async {
        let fixture = makeFixture(isSessionIdle: { _ in false })

        await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: 5)

        XCTAssertEqual(fixture.state.steps, [
            "cancel-unload", "prepare-runtime", "readiness", "model-exists", "configuration", "idle-check-1"
        ])
        XCTAssertEqual(fixture.state.idleChecks, 1)
        XCTAssertFalse(fixture.state.bootstrapModelWasPrepared)
        XCTAssertTrue(fixture.state.diagnostics.isEmpty)
        XCTAssertFalse(fixture.state.unloadWasScheduled)
    }

    func testPrewarmCancelsWhenSessionStartsAfterFinalIdleCheck() async {
        let fixture = makeFixture(isSessionIdle: { state in state.idleChecks == 1 })

        await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: 6)

        XCTAssertEqual(fixture.state.steps, [
            "cancel-unload", "prepare-runtime", "readiness", "model-exists", "configuration",
            "idle-check-1", "bootstrap-prepare", "idle-check-2"
        ])
        XCTAssertFalse(fixture.state.bootstrapModelWasPrepared)
        XCTAssertTrue(fixture.state.diagnostics.isEmpty)
        XCTAssertFalse(fixture.state.unloadWasScheduled)
        XCTAssertTrue(fixture.state.statusGenerations.isEmpty)
    }

    func testSuccessfulPrewarmPreservesOrderAndSchedulesUnload() async {
        let fixture = makeFixture()

        await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: 9)

        XCTAssertEqual(fixture.state.steps, [
            "cancel-unload", "prepare-runtime", "readiness", "model-exists", "configuration",
            "idle-check-1", "bootstrap-prepare", "idle-check-2", "validate-session", "diagnostic", "debug", "schedule-unload"
        ])
        XCTAssertTrue(fixture.state.bootstrapModelWasPrepared)
        XCTAssertTrue(fixture.state.unloadWasScheduled)
        XCTAssertEqual(fixture.state.diagnostics, ["ASR runtime ready (standard model loaded)."])
        XCTAssertTrue(fixture.state.statusGenerations.isEmpty)
    }

    func testCancellationIsSilent() async {
        let fixture = makeFixture(installedRuntimeError: CancellationError())

        await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: 11)

        XCTAssertEqual(fixture.state.steps, ["cancel-unload", "prepare-runtime"])
        XCTAssertTrue(fixture.state.statusGenerations.isEmpty)
        XCTAssertTrue(fixture.state.diagnostics.isEmpty)
    }

    func testErrorUsesCapturedGenerationAndPreservesPublicationOrder() async {
        let statusCoordinator = DictationSessionStatusCoordinator()
        let capturedGeneration = statusCoordinator.currentGeneration()
        let statuses = StatusRecorder()
        let fixture = makeFixture(
            installedRuntimeError: TestError.failed,
            publishErrorStatus: { generation in
                if statusCoordinator.isCurrent(generation: generation) {
                    statuses.values.append(.error)
                }
            })
        statusCoordinator.begin(sessionID: UUID())

        await fixture.coordinator.prepareRuntimeIfModelAvailable(statusGeneration: capturedGeneration)

        XCTAssertEqual(fixture.state.steps, ["cancel-unload", "prepare-runtime", "status", "diagnostic", "debug"])
        XCTAssertEqual(fixture.state.statusGenerations, [capturedGeneration])
        XCTAssertTrue(statuses.values.isEmpty)
        XCTAssertEqual(fixture.state.diagnostics, ["ASR init failed: failed"])
    }

    private func makeFixture(
        preparationState: SpeechRuntimePreparationState = SpeechRuntimePreparationState(
            isPrepared: false,
            isPreparing: false,
            hasActiveSession: false),
        modelExists: Bool = true,
        isSessionIdle: (@Sendable (FixtureState) -> Bool)? = nil,
        installedRuntimeError: Error? = nil,
        publishErrorStatus: @escaping @Sendable (UInt64) -> Void = { _ in }
    ) -> Fixture {
        let state = FixtureState()
        let root = URL(fileURLWithPath: "/speech-runtime")
        let runtime = InstalledWhisperRuntime(
            rootDirectoryURL: root,
            cliURL: root.appendingPathComponent("whisper-cli"),
            modelsDirectoryURL: root.appendingPathComponent("models"),
            availableModelFileNames: ["ggml-base.bin"],
            defaultModelFileName: "ggml-base.bin",
            manifest: nil)
        let operations = SpeechRuntimePreparationOperations(
            cancelPendingUnloadAndWait: {
                state.steps.append("cancel-unload")
            },
            prepareInstalledRuntime: {
                state.steps.append("prepare-runtime")
                if let installedRuntimeError { throw installedRuntimeError }
                return runtime
            },
            preparationState: {
                state.steps.append("readiness")
                return preparationState
            },
            modelExists: { modelURL in
                XCTAssertEqual(modelURL.lastPathComponent, "ggml-base.bin")
                state.steps.append("model-exists")
                return modelExists
            },
            makeBootstrapConfiguration: {
                state.steps.append("configuration")
                return ASRConfig(
                    languageHint: "de",
                    initialPrompt: nil,
                    translationMode: .original,
                    modelID: LocalVoiceModelCatalog.defaultModelID,
                    latencyProfile: .streaming,
                    threadCount: 4,
                    beamSize: 1,
                    chunkMilliseconds: 280)
            },
            isSessionIdle: {
                state.idleChecks += 1
                state.steps.append("idle-check-\(state.idleChecks)")
                return isSessionIdle?(state) ?? true
            },
            prepareBootstrapModel: { modelURL, configuration, isSessionCurrent in
                XCTAssertEqual(modelURL.lastPathComponent, "ggml-base.bin")
                XCTAssertEqual(configuration.modelID, LocalVoiceModelCatalog.defaultModelID)
                state.steps.append("bootstrap-prepare")
                guard isSessionCurrent() else { throw CancellationError() }
                state.bootstrapModelWasPrepared = true
                state.steps.append("validate-session")
            },
            scheduleUnload: {
                state.steps.append("schedule-unload")
                state.unloadWasScheduled = true
            },
            publishErrorStatus: { generation in
                state.steps.append("status")
                state.statusGenerations.append(generation)
                publishErrorStatus(generation)
            },
            publishDiagnostic: { message in
                state.steps.append("diagnostic")
                state.diagnostics.append(message)
            },
            publishDebug: { _ in state.steps.append("debug") })
        return Fixture(
            coordinator: SpeechRuntimePreparationCoordinator(operations: operations),
            state: state)
    }

    private struct Fixture {
        let coordinator: SpeechRuntimePreparationCoordinator
        let state: FixtureState
    }

    private final class FixtureState: @unchecked Sendable {
        var steps: [String] = []
        var idleChecks = 0
        var diagnostics: [String] = []
        var statusGenerations: [UInt64] = []
        var bootstrapModelWasPrepared = false
        var unloadWasScheduled = false
    }

    private final class StatusRecorder: @unchecked Sendable {
        var values: [DictationRuntimeStatus] = []
    }

    private enum TestError: Error, LocalizedError {
        case failed

        var errorDescription: String? { "failed" }
    }
}
