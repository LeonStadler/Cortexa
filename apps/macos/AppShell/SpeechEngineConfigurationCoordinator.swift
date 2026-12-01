import ASRCore
import Foundation

/// Delegates runtime-specific model resolution to adapters and coordinates shared engine lifecycle.
/// Dictation session admission and processing transitions remain owned by `DictationRuntime`.
struct SpeechEngineConfigurationCoordinator {
    typealias EventHandler = SpeechRecognitionRuntimeController.EventHandler
    typealias SessionValidator = @Sendable (UUID) -> Bool
    typealias StartTaskValidator = @Sendable (UUID) throws -> Void

    private let runtimeController: SpeechRecognitionRuntimeController
    private let runtimeAdapterRegistry: SpeechModelRuntimeAdapterRegistry
    private let sessionIsCurrent: SessionValidator
    private let ensureStartTaskActive: StartTaskValidator
    private let eventHandlerProvider: @Sendable () -> EventHandler
    private let publishDebug: @Sendable (String) -> Void

    init(
        runtimeController: SpeechRecognitionRuntimeController,
        configurationResolver: SpeechRuntimeConfigurationResolver,
        artifactLocator: SpeechModelArtifactLocator,
        bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator,
        sessionIsCurrent: @escaping SessionValidator,
        ensureStartTaskActive: @escaping StartTaskValidator,
        eventHandlerProvider: @escaping @Sendable () -> EventHandler,
        publishStatus: @escaping @Sendable (DictationRuntimeStatus, UUID) -> Void,
        publishDiagnostic: @escaping @Sendable (String) -> Void,
        publishDebug: @escaping @Sendable (String) -> Void
    ) {
        self.runtimeController = runtimeController
        self.runtimeAdapterRegistry = SpeechModelRuntimeAdapterRegistry(
            configurationResolver: configurationResolver,
            artifactLocator: artifactLocator,
            bundledRuntimeCoordinator: bundledRuntimeCoordinator,
            installedNemoModelURLProvider: { fileName in
                try? VoiceModelInstaller.parakeetModelURL(fileName: fileName)
            },
            publishStatus: publishStatus,
            publishDiagnostic: publishDiagnostic,
            publishDebug: publishDebug)
        self.sessionIsCurrent = sessionIsCurrent
        self.ensureStartTaskActive = ensureStartTaskActive
        self.eventHandlerProvider = eventHandlerProvider
        self.publishDebug = publishDebug
    }

    func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime {
        try await runtimeAdapterRegistry.prepareInstalledRuntime()
    }

    func snapshot() -> SpeechRecognitionRuntimeController.Snapshot {
        runtimeController.snapshot()
    }

    func currentEngine() -> any SpeechRecognitionEngine {
        runtimeController.currentEngine()
    }

    func prepare(
        modelAt path: URL,
        config: ASRConfig,
        runtime: VoiceModelRuntime,
        sessionID: UUID?,
        isSessionCurrent: @escaping @Sendable () -> Bool,
        onEvent: @escaping EventHandler
    ) async throws {
        try await runtimeController.prepare(
            modelAt: path,
            config: config,
            runtime: runtime,
            sessionID: sessionID,
            isSessionCurrent: isSessionCurrent,
            onEvent: onEvent)
    }

    func cancelPreparationAndWait() async {
        await runtimeController.cancelPreparationAndWait()
    }

    func bindCallbacks(sessionID: UUID?, onEvent: @escaping EventHandler) {
        runtimeController.bindCallbacks(sessionID: sessionID, onEvent: onEvent)
    }

    func invalidateCallbacks() {
        runtimeController.invalidateCallbacks()
    }

    func loadedModelID() -> String? {
        runtimeController.loadedModelID()
    }

    func releaseModelBeforeRemoval(modelID: String, sessionIsActive: Bool) throws {
        try runtimeController.releaseModelBeforeRemoval(
            modelID: modelID,
            sessionIsActive: sessionIsActive)
    }

    func unloadToDefault() throws {
        try runtimeController.unloadToDefault()
    }

    func configure(
        for options: DictationStartOptions,
        runtimeMode: DictationMode,
        sessionID: UUID
    ) async throws {
        await cancelPreparationAndWait()
        try Task.checkCancellation()

        let requestedModel = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true)
        let preparation = try await runtimeAdapterRegistry.resolve(
            SpeechModelRuntimeAdapterRequest(
                options: options,
                runtimeMode: runtimeMode,
                sessionID: sessionID,
                requestedModel: requestedModel))

        let didPrepare = try await prepareSpeechEngine(
            descriptor: preparation.resolution.modelDescriptor,
            modelURL: preparation.modelURL,
            configuration: preparation.resolution.asrConfiguration,
            sessionID: sessionID,
            onPreparation: preparation.onPreparation)
        guard didPrepare else {
            if !preparation.usesManagedRuntime {
                publishDebug("engine.configure.reuse model=\(preparation.modelURL.lastPathComponent)")
            }
            return
        }
        guard !preparation.usesManagedRuntime else { return }
        publishDebug(
            "engine.configure.loaded model=\(preparation.modelURL.lastPathComponent) latency=\(preparation.resolution.asrConfiguration.latencyProfile.rawValue) threads=\(preparation.resolution.asrConfiguration.threadCount) beam=\(preparation.resolution.asrConfiguration.beamSize) chunkMs=\(preparation.resolution.asrConfiguration.chunkMilliseconds)")
    }

    private func prepareSpeechEngine(
        descriptor: VoiceModelDescriptor,
        modelURL: URL,
        configuration: ASRConfig,
        sessionID: UUID,
        onPreparation: () -> Void
    ) async throws -> Bool {
        let current = runtimeController.snapshot()
        guard current.loadedModelPath != modelURL
                || current.loadedConfig != configuration
                || current.runtime != descriptor.runtime
        else {
            runtimeController.bindCallbacks(
                sessionID: sessionID,
                onEvent: eventHandlerProvider())
            return false
        }

        onPreparation()
        try await runtimeController.prepare(
            modelAt: modelURL,
            config: configuration,
            runtime: descriptor.runtime,
            sessionID: sessionID,
            isSessionCurrent: { [sessionIsCurrent] in sessionIsCurrent(sessionID) },
            onEvent: eventHandlerProvider())
        try ensureStartTaskActive(sessionID)
        return true
    }
}
