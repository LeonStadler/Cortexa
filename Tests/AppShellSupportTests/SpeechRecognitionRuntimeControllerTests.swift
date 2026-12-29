import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
import Foundation
import SnippetCore
import XCTest
@testable import AppShellSupport

final class SpeechRecognitionRuntimeControllerTests: XCTestCase {
    func testRemovalReservationBlocksItsModelAndTokenScopedEndDoesNotClearNewLease() async throws {
        let engine = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: engine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in RuntimeControllerTestEngine() })
        let oldToken = UUID()
        try controller.reserveModelRemoval(
            modelID: "whisper.standard",
            token: oldToken,
            sessionIsActive: false,
            sessionIsStarting: false)

        do {
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/standard.bin"),
                config: Self.makeConfig(modelID: "whisper.standard"),
                runtime: .whisperCpp,
                sessionID: UUID(),
                isSessionCurrent: { true },
                onEvent: { _ in })
            XCTFail("A reserved model must not prepare from a captured request.")
        } catch let error as ASREngineError {
            guard case .backendUnavailable = error else {
                return XCTFail("Expected a model-removal error, got \(error).")
            }
        }

        controller.endModelRemoval(modelID: "whisper.standard", token: UUID())
        XCTAssertEqual(controller.modelRemovalReservationsSnapshot(), ["whisper.standard"])
        controller.endModelRemoval(modelID: "whisper.standard", token: oldToken)
        XCTAssertTrue(controller.modelRemovalReservationsSnapshot().isEmpty)

        try await controller.prepare(
            modelAt: URL(fileURLWithPath: "/models/standard.bin"),
            config: Self.makeConfig(modelID: "whisper.standard"),
            runtime: .whisperCpp,
            sessionID: UUID(),
            isSessionCurrent: { true },
            onEvent: { _ in })
    }

    func testRemovalReservationRejectsStartingSessionAndPendingPrepare() async throws {
        let engine = RuntimeControllerTestEngine {
            try await Task.sleep(nanoseconds: 120_000_000)
        }
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: engine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in RuntimeControllerTestEngine() })
        XCTAssertThrowsError(try controller.reserveModelRemoval(
            modelID: "whisper.standard",
            token: UUID(),
            sessionIsActive: false,
            sessionIsStarting: true))

        let prepare = Task.detached { @Sendable in
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/standard.bin"),
                config: Self.makeConfig(modelID: "whisper.standard"),
                runtime: .whisperCpp,
                sessionID: UUID(),
                isSessionCurrent: { true },
                onEvent: { _ in })
        }
        while !controller.snapshot().isPreparing { await Task.yield() }
        XCTAssertThrowsError(try controller.reserveModelRemoval(
            modelID: "whisper.standard",
            token: UUID(),
            sessionIsActive: false,
            sessionIsStarting: false))
        try await prepare.value
    }

    func testRemovingLoadedTargetReleasesItButRemovingAnotherModelDoesNot() async throws {
        let targetEngine = RuntimeControllerTestEngine()
        let targetController = SpeechRecognitionRuntimeController(
            initialEngine: targetEngine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in RuntimeControllerTestEngine() })
        try await targetController.prepare(
            modelAt: URL(fileURLWithPath: "/models/standard.bin"),
            config: Self.makeConfig(modelID: "whisper.standard"),
            runtime: .whisperCpp,
            sessionID: UUID(),
            isSessionCurrent: { true },
            onEvent: { _ in })
        XCTAssertThrowsError(try targetController.reserveModelRemoval(
            modelID: "whisper.standard",
            token: UUID(),
            sessionIsActive: true,
            sessionIsStarting: false))
        let targetToken = UUID()
        try targetController.reserveModelRemoval(
            modelID: "whisper.standard",
            token: targetToken,
            sessionIsActive: false,
            sessionIsStarting: false)
        XCTAssertTrue(try targetController.releaseModelForRemoval(
            modelID: "whisper.standard",
            token: targetToken))
        XCTAssertTrue(targetEngine.wasReleased)
        XCTAssertNil(targetController.loadedModelID())

        let unrelatedEngine = RuntimeControllerTestEngine()
        let unrelatedSessionID = UUID()
        let unrelatedEvents = LockedRuntimeEvents()
        let unrelatedController = SpeechRecognitionRuntimeController(
            initialEngine: unrelatedEngine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in RuntimeControllerTestEngine() })
        try await unrelatedController.prepare(
            modelAt: URL(fileURLWithPath: "/models/pro.bin"),
            config: Self.makeConfig(modelID: "whisper.pro"),
            runtime: .whisperCpp,
            sessionID: unrelatedSessionID,
            isSessionCurrent: { true },
            onEvent: { unrelatedEvents.append($0) })
        let activePartial = try XCTUnwrap(unrelatedEngine.onPartial)
        let otherToken = UUID()
        try unrelatedController.reserveModelRemoval(
            modelID: "whisper.standard",
            token: otherToken,
            sessionIsActive: false,
            sessionIsStarting: false)
        XCTAssertFalse(try unrelatedController.releaseModelForRemoval(
            modelID: "whisper.standard",
            token: otherToken))
        XCTAssertFalse(unrelatedEngine.wasReleased)
        XCTAssertEqual(unrelatedController.loadedModelID(), "whisper.pro")
        activePartial(PartialTranscript(text: "still active", sequenceNumber: 1))
        XCTAssertEqual(unrelatedEvents.values.count, 1)
    }

    func testRemovalReservationDoesNotBlockAnotherModelPreparation() async throws {
        let engine = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: engine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in RuntimeControllerTestEngine() })
        let token = UUID()
        try controller.reserveModelRemoval(
            modelID: "whisper.standard",
            token: token,
            sessionIsActive: false,
            sessionIsStarting: false)

        try await controller.prepare(
            modelAt: URL(fileURLWithPath: "/models/pro.bin"),
            config: Self.makeConfig(modelID: "whisper.pro"),
            runtime: .whisperCpp,
            sessionID: UUID(),
            isSessionCurrent: { true },
            onEvent: { _ in })

        XCTAssertEqual(controller.loadedModelID(), "whisper.pro")
        controller.endModelRemoval(modelID: "whisper.standard", token: token)
    }

    func testConcurrentIdenticalPrepareSharesTheInFlightEngineLoad() async throws {
        let engine = RuntimeControllerTestEngine {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: engine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in RuntimeControllerTestEngine() }
        )
        let config = Self.makeConfig(modelID: "whisper.standard")
        let sessionID = UUID()
        let first = Task.detached { @Sendable in
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/standard.bin"),
                config: config,
                runtime: .whisperCpp,
                sessionID: sessionID,
                isSessionCurrent: { true },
                onEvent: { _ in })
        }
        try await Task.sleep(nanoseconds: 10_000_000)
        let second = Task.detached { @Sendable in
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/standard.bin"),
                config: config,
                runtime: .whisperCpp,
                sessionID: sessionID,
                isSessionCurrent: { true },
                onEvent: { _ in })
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(engine.prepareCount, 1)
        try await first.value
        try await second.value
        XCTAssertEqual(engine.prepareCount, 1)
    }

    func testRuntimeSwitchReleasesOldEngineAndRejectsLateCallback() async throws {
        let whisper = RuntimeControllerTestEngine()
        let fluid = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: whisper,
            initialRuntime: .whisperCpp,
            engineFactory: { runtime in
                guard runtime == .fluidAudio else { return RuntimeControllerTestEngine() }
                return fluid
            }
        )
        let originalSession = UUID()
        let receivedEvents = LockedRuntimeEvents()
        try await controller.prepare(
            modelAt: URL(fileURLWithPath: "/models/standard.bin"),
            config: Self.makeConfig(modelID: "whisper.standard"),
            runtime: .whisperCpp,
            sessionID: originalSession,
            isSessionCurrent: { true },
            onEvent: { receivedEvents.append($0) })
        let latePartial = try XCTUnwrap(whisper.onPartial)

        try await controller.prepare(
            modelAt: URL(fileURLWithPath: "/models/phonon.mlmodelc"),
            config: Self.makeConfig(modelID: "fermion.phonon2"),
            runtime: .fluidAudio,
            sessionID: UUID(),
            isSessionCurrent: { true },
            onEvent: { receivedEvents.append($0) })

        XCTAssertTrue(whisper.wasReleased)
        let currentEngine = controller.currentEngine()
        XCTAssertTrue(currentEngine === fluid)
        latePartial(PartialTranscript(text: "stale", sequenceNumber: 1))
        XCTAssertTrue(receivedEvents.values.isEmpty)
    }

    func testCancelledSupersededPrepareDoesNotReplaceNewerEngine() async throws {
        let slowWhisper = RuntimeControllerTestEngine {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let fluid = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: slowWhisper,
            initialRuntime: .whisperCpp,
            engineFactory: { runtime in
                runtime == .fluidAudio ? fluid : RuntimeControllerTestEngine()
            }
        )
        let first = Task.detached { @Sendable in
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/standard.bin"),
                config: Self.makeConfig(modelID: "whisper.standard"),
                runtime: .whisperCpp,
                sessionID: UUID(),
                isSessionCurrent: { true },
                onEvent: { _ in })
        }
        try await Task.sleep(nanoseconds: 10_000_000)
        let second = Task.detached { @Sendable in
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/phonon.mlmodelc"),
                config: Self.makeConfig(modelID: "fermion.phonon2"),
                runtime: .fluidAudio,
                sessionID: UUID(),
                isSessionCurrent: { true },
                onEvent: { _ in })
        }
        do {
            try await first.value
            XCTFail("The superseded preparation should be cancelled.")
        } catch is CancellationError {
        }
        try await second.value
        XCTAssertTrue(slowWhisper.wasReleased)
        let currentEngine = controller.currentEngine()
        XCTAssertTrue(currentEngine === fluid)
    }

    func testForegroundPreparationCanCancelAndWaitForBackgroundWarmup() async throws {
        let warmupEngine = RuntimeControllerTestEngine {
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        let foregroundEngine = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: warmupEngine,
            initialRuntime: .whisperCpp,
            engineFactory: { runtime in
                runtime == .fluidAudio ? foregroundEngine : RuntimeControllerTestEngine()
            }
        )
        let warmup = Task.detached { @Sendable in
            try await controller.prepare(
                modelAt: URL(fileURLWithPath: "/models/standard.bin"),
                config: Self.makeConfig(modelID: "whisper.standard"),
                runtime: .whisperCpp,
                sessionID: nil,
                isSessionCurrent: { true },
                onEvent: { _ in })
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(controller.snapshot().isPreparing)

        await controller.cancelPreparationAndWait()
        do {
            try await warmup.value
            XCTFail("The background warmup should be cancelled before foreground preparation.")
        } catch is CancellationError {
        }

        XCTAssertFalse(controller.snapshot().isPreparing)
        XCTAssertTrue(warmupEngine.wasReleased)
        let foregroundSessionID = UUID()
        try await controller.prepare(
            modelAt: URL(fileURLWithPath: "/models/phonon.mlmodelc"),
            config: Self.makeConfig(modelID: "fermion.phonon2"),
            runtime: .fluidAudio,
            sessionID: foregroundSessionID,
            isSessionCurrent: { true },
            onEvent: { _ in })

        XCTAssertTrue(controller.currentEngine() === foregroundEngine)
        XCTAssertEqual(controller.snapshot().loadedConfig?.modelID, "fermion.phonon2")
    }

    func testConfigurationCoordinatorPreparesAndReusesSelectedManagedModel() async throws {
        let whisperEngine = RuntimeControllerTestEngine()
        let fluidEngine = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: whisperEngine,
            initialRuntime: .whisperCpp,
            engineFactory: { runtime in
                runtime == .fluidAudio ? fluidEngine : RuntimeControllerTestEngine()
            })
        let modelURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("phonon-2-model.mlmodelc")
        let artifactLocator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { modelURL.deletingLastPathComponent() },
            parakeetModelURLProvider: { _ in modelURL },
            nativeModelURLProvider: { _ in modelURL })
        let coordinator = SpeechEngineConfigurationCoordinator(
            runtimeController: controller,
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            artifactLocator: artifactLocator,
            bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator(
                prepareOperation: { throw CancellationError() }),
            sessionIsCurrent: { _ in true },
            ensureStartTaskActive: { _ in },
            eventHandlerProvider: { { _ in } },
            publishStatus: { _, _ in },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })

        let options = makeFluidOptions()
        let sessionID = UUID()
        let resolvedModel = try await coordinator.resolveModel(for: options, sessionID: sessionID)
        do {
            _ = try await coordinator.configure(
                resolvedModel: resolvedModel,
                runtimeMode: .streaming,
                sessionID: UUID())
            XCTFail("A resolved model must not configure a different session.")
        } catch is CancellationError {
            XCTAssertEqual(fluidEngine.prepareCount, 0)
        }
        let first = try await coordinator.configure(
            resolvedModel: resolvedModel,
            runtimeMode: .streaming,
            sessionID: sessionID)
        let reused = try await coordinator.configure(
            resolvedModel: resolvedModel,
            runtimeMode: .streaming,
            sessionID: sessionID)

        XCTAssertEqual(coordinator.snapshot().loadedConfig?.modelID, "fermion.phonon2")
        XCTAssertEqual(coordinator.snapshot().loadedModelPath, modelURL)
        XCTAssertEqual(fluidEngine.prepareCount, 1)
        XCTAssertTrue(first.didPrepareEngine)
        XCTAssertFalse(reused.didPrepareEngine)
        XCTAssertEqual(first.resolvedModel.artifact, resolvedModel.artifact)
        XCTAssertEqual(reused.resolvedModel.artifact, resolvedModel.artifact)
        XCTAssertEqual(first.asrConfiguration.modelID, "fermion.phonon2")
        XCTAssertEqual(reused.asrConfiguration.modelID, "fermion.phonon2")
    }

    func testFallbackResolutionStaysAuthoritativeAcrossPrepareReuseAndFinalMode() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("speech-fallback-resolution-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaultModelURL = modelsDirectory.appendingPathComponent("ggml-base.bin")
        try Data().write(to: defaultModelURL)
        let runtime = InstalledWhisperRuntime(
            rootDirectoryURL: root,
            cliURL: root.appendingPathComponent("whisper-cli"),
            modelsDirectoryURL: modelsDirectory,
            availableModelFileNames: [defaultModelURL.lastPathComponent],
            defaultModelFileName: defaultModelURL.lastPathComponent,
            manifest: nil)
        let engine = RuntimeControllerTestEngine()
        let controller = SpeechRecognitionRuntimeController(
            initialEngine: engine,
            initialRuntime: .whisperCpp,
            engineFactory: { _ in engine })
        let coordinator = SpeechEngineConfigurationCoordinator(
            runtimeController: controller,
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            artifactLocator: SpeechModelArtifactLocator(
                whisperModelsDirectoryProvider: { modelsDirectory },
                parakeetModelURLProvider: { _ in root.appendingPathComponent("missing-nemo.gguf") },
                nativeModelURLProvider: { _ in root.appendingPathComponent("unused-fluid") }),
            bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator(
                prepareOperation: { runtime }),
            sessionIsCurrent: { _ in true },
            ensureStartTaskActive: { _ in },
            eventHandlerProvider: { { _ in } },
            publishStatus: { _, _ in },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })
        let options = makeWhisperFallbackOptions()
        let sessionID = UUID()
        let resolvedModel = try await coordinator.resolveModel(for: options, sessionID: sessionID)

        let streaming = try await coordinator.configure(
            resolvedModel: resolvedModel,
            runtimeMode: .streaming,
            sessionID: sessionID)
        let finalization = try await coordinator.configure(
            resolvedModel: resolvedModel,
            runtimeMode: .finalize,
            sessionID: sessionID)
        let reusedFinalization = try await coordinator.configure(
            resolvedModel: resolvedModel,
            runtimeMode: .finalize,
            sessionID: sessionID)

        XCTAssertEqual(resolvedModel.artifact.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(resolvedModel.artifact.artifactURL, defaultModelURL)
        XCTAssertTrue(streaming.didPrepareEngine)
        XCTAssertTrue(finalization.didPrepareEngine)
        XCTAssertFalse(reusedFinalization.didPrepareEngine)
        XCTAssertEqual(streaming.asrConfiguration.latencyProfile, .streaming)
        XCTAssertEqual(finalization.asrConfiguration.latencyProfile, .quality)
        XCTAssertEqual(streaming.resolvedModel.artifact, resolvedModel.artifact)
        XCTAssertEqual(finalization.resolvedModel.artifact, resolvedModel.artifact)
        XCTAssertEqual(reusedFinalization.resolvedModel.artifact, resolvedModel.artifact)
        XCTAssertEqual(engine.prepareCount, 2)
    }

    func testConfigureRejectsExpiredSessionBeforeReusingLoadedEngine() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("speech-expired-resolution-\(UUID().uuidString)", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let modelURL = modelsDirectory.appendingPathComponent("ggml-base.bin")
        try Data().write(to: modelURL)
        let sessionValidity = LockedRuntimeSessionValidity()
        let runtime = InstalledWhisperRuntime(
            rootDirectoryURL: root,
            cliURL: root.appendingPathComponent("whisper-cli"),
            modelsDirectoryURL: modelsDirectory,
            availableModelFileNames: [modelURL.lastPathComponent],
            defaultModelFileName: modelURL.lastPathComponent,
            manifest: nil)
        let engine = RuntimeControllerTestEngine()
        let coordinator = SpeechEngineConfigurationCoordinator(
            runtimeController: SpeechRecognitionRuntimeController(
                initialEngine: engine,
                initialRuntime: .whisperCpp,
                engineFactory: { _ in engine }),
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            artifactLocator: SpeechModelArtifactLocator(
                whisperModelsDirectoryProvider: { modelsDirectory },
                parakeetModelURLProvider: { _ in root.appendingPathComponent("missing-nemo.gguf") },
                nativeModelURLProvider: { _ in root.appendingPathComponent("unused-fluid") }),
            bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator(
                prepareOperation: { runtime }),
            sessionIsCurrent: { _ in sessionValidity.isValid },
            ensureStartTaskActive: { _ in
                guard sessionValidity.isValid else { throw CancellationError() }
            },
            eventHandlerProvider: { { _ in } },
            publishStatus: { _, _ in },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })

        let sessionID = UUID()
        let resolvedModel = try await coordinator.resolveModel(
            for: makeWhisperFallbackOptions(),
            sessionID: sessionID)
        let initialConfiguration = try await coordinator.configure(
            resolvedModel: resolvedModel,
            runtimeMode: .streaming,
            sessionID: sessionID)
        XCTAssertTrue(initialConfiguration.didPrepareEngine)
        XCTAssertEqual(engine.prepareCount, 1)

        sessionValidity.invalidate()
        do {
            _ = try await coordinator.configure(
                resolvedModel: resolvedModel,
                runtimeMode: .streaming,
                sessionID: sessionID)
            XCTFail("Configuration should fail after its start task expires.")
        } catch is CancellationError {
            XCTAssertEqual(engine.prepareCount, 1)
        }
    }

    private func makeFluidOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: VoiceProviderID.fermionPhonon.rawValue,
            selectedVoiceModelID: "fermion.phonon2",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }

    private func makeWhisperFallbackOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .fast,
            selectedVoiceProviderID: VoiceProviderID.whisperCpp.rawValue,
            selectedVoiceModelID: "whisper.ultra",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }

    private static func makeConfig(modelID: String) -> ASRConfig {
        ASRConfig(
            languageHint: "en",
            modelID: modelID,
            latencyProfile: .streaming)
    }
}

private final class RuntimeControllerTestEngine: SpeechRecognitionEngine, @unchecked Sendable {
    var onFailure: ((Error) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onPartial: ((PartialTranscript) -> Void)?
    var onFinalSegment: ((FinalSegment) -> Void)?

    private let lock = NSLock()
    private let prepareOperation: @Sendable () async throws -> Void
    private var storedPrepareCount = 0
    private var storedWasReleased = false

    var prepareCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedPrepareCount
    }

    var wasReleased: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedWasReleased
    }

    init(prepareOperation: @escaping @Sendable () async throws -> Void = {}) {
        self.prepareOperation = prepareOperation
    }

    func prepare(modelAt path: URL, config: ASRConfig) async throws {
        incrementPrepareCount()
        try await prepareOperation()
    }

    private func incrementPrepareCount() {
        lock.lock()
        storedPrepareCount += 1
        lock.unlock()
    }

    func startStreaming() throws {}
    func startStreamingForFileTranscription() throws {}
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {}
    func finishStreamingForFileTranscription() async throws {}
    func stopStreaming() async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func resetStreaming() {}
    func cancelStreaming() {}
    func cancelStreamingAndWait() async { cancelStreaming() }

    func releaseResources() {
        lock.lock()
        storedWasReleased = true
        lock.unlock()
    }

    func transcribeFile(url: URL) async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }

    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }
}

private final class LockedRuntimeEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [SpeechRecognitionRuntimeEvent] = []

    var values: [SpeechRecognitionRuntimeEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    func append(_ event: SpeechRecognitionRuntimeEvent) {
        lock.lock()
        storedValues.append(event)
        lock.unlock()
    }
}

private final class LockedRuntimeSessionValidity: @unchecked Sendable {
    private let lock = NSLock()
    private var storedIsValid = true

    var isValid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedIsValid
    }

    func invalidate() {
        lock.lock()
        storedIsValid = false
        lock.unlock()
    }
}
