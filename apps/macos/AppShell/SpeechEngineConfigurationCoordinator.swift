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
            nemoRuntimeIsAvailable: {
                VoiceModelInstaller.nemoRuntimeStatusSnapshot().isAvailable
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

    func modelRemovalReservationsSnapshot() -> Set<String> {
        runtimeController.modelRemovalReservationsSnapshot()
    }

    func reserveModelRemoval(
        modelID: String,
        token: UUID,
        sessionIsActive: Bool,
        sessionIsStarting: Bool
    ) throws {
        try runtimeController.reserveModelRemoval(
            modelID: modelID,
            token: token,
            sessionIsActive: sessionIsActive,
            sessionIsStarting: sessionIsStarting)
    }

    func releaseModelForRemoval(_ lease: SpeechModelRemovalLease) throws -> Bool {
        try runtimeController.releaseModelForRemoval(modelID: lease.modelID, token: lease.token)
    }

    func endModelRemoval(_ lease: SpeechModelRemovalLease) {
        runtimeController.endModelRemoval(modelID: lease.modelID, token: lease.token)
    }

    func unloadToDefault() throws {
        try runtimeController.unloadToDefault()
    }

    /// Resolves the selected or fallback model and its exact artifact without choosing an ASR mode.
    func resolveModel(
        for options: DictationStartOptions,
        sessionID: UUID
    ) async throws -> SpeechModelRuntimeResolution {
        await cancelPreparationAndWait()
        try Task.checkCancellation()

        let requestedModel = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true)
        let resolvedModel = try await runtimeAdapterRegistry.resolve(
            SpeechModelRuntimeAdapterRequest(
                options: options,
                sessionID: sessionID,
                requestedModel: requestedModel,
                unavailableModelIDs: modelRemovalReservationsSnapshot()))
        try Task.checkCancellation()
        try ensureStartTaskActive(sessionID)
        return resolvedModel
    }

    /// Applies a caller-supplied final mode to an already-resolved model and prepares or reuses it.
    func configure(
        resolvedModel: SpeechModelRuntimeResolution,
        runtimeMode: DictationMode,
        sessionID: UUID
    ) async throws -> SpeechEngineConfigurationResult {
        guard resolvedModel.sessionID == sessionID else {
            throw CancellationError()
        }
        await cancelPreparationAndWait()
        try Task.checkCancellation()
        try ensureStartTaskActive(sessionID)
        let configurationResolution = runtimeAdapterRegistry.configure(
            resolvedModel: resolvedModel,
            runtimeMode: runtimeMode)

        let didPrepare = try await prepareSpeechEngine(
            descriptor: resolvedModel.artifact.modelDescriptor,
            modelURL: resolvedModel.artifact.artifactURL,
            configuration: configurationResolution.asrConfiguration,
            sessionID: sessionID,
            onPreparation: resolvedModel.onPreparation)
        try Task.checkCancellation()
        try ensureStartTaskActive(sessionID)
        guard didPrepare else {
            if !resolvedModel.usesManagedRuntime {
                publishDebug("engine.configure.reuse model=\(resolvedModel.artifact.artifactURL.lastPathComponent)")
            }
            return SpeechEngineConfigurationResult(
                resolvedModel: resolvedModel,
                asrConfiguration: configurationResolution.asrConfiguration,
                didPrepareEngine: false)
        }
        guard !resolvedModel.usesManagedRuntime else {
            return SpeechEngineConfigurationResult(
                resolvedModel: resolvedModel,
                asrConfiguration: configurationResolution.asrConfiguration,
                didPrepareEngine: true)
        }
        let decoderSummary = configurationResolution.asrConfiguration.whisperDecodingOptions.map {
            "threads=\($0.threadCount) beam=\($0.beamSize) chunkMs=\($0.chunkMilliseconds)"
        } ?? "decoder=runtime-default"
        publishDebug(
            "engine.configure.loaded model=\(resolvedModel.artifact.artifactURL.lastPathComponent) latency=\(configurationResolution.asrConfiguration.latencyProfile.rawValue) \(decoderSummary)")
        return SpeechEngineConfigurationResult(
            resolvedModel: resolvedModel,
            asrConfiguration: configurationResolution.asrConfiguration,
            didPrepareEngine: true)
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
