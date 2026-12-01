import ASRCore
import Foundation

/// Owns the active ASR adapter and resolves catalog selections to prepared runtime artifacts.
/// Dictation session admission and processing transitions remain owned by `DictationRuntime`.
struct SpeechEngineConfigurationCoordinator {
    typealias EventHandler = SpeechRecognitionRuntimeController.EventHandler
    typealias SessionValidator = @Sendable (UUID) -> Bool
    typealias StartTaskValidator = @Sendable (UUID) throws -> Void

    private let runtimeController: SpeechRecognitionRuntimeController
    private let configurationResolver: SpeechRuntimeConfigurationResolver
    private let artifactLocator: SpeechModelArtifactLocator
    private let bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator
    private let sessionIsCurrent: SessionValidator
    private let ensureStartTaskActive: StartTaskValidator
    private let eventHandlerProvider: @Sendable () -> EventHandler
    private let publishStatus: @Sendable (DictationRuntimeStatus, UUID) -> Void
    private let publishDiagnostic: @Sendable (String) -> Void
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
        self.configurationResolver = configurationResolver
        self.artifactLocator = artifactLocator
        self.bundledRuntimeCoordinator = bundledRuntimeCoordinator
        self.sessionIsCurrent = sessionIsCurrent
        self.ensureStartTaskActive = ensureStartTaskActive
        self.eventHandlerProvider = eventHandlerProvider
        self.publishStatus = publishStatus
        self.publishDiagnostic = publishDiagnostic
        self.publishDebug = publishDebug
    }

    func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime {
        let runtime = try await bundledRuntimeCoordinator.prepare()
        publishDiagnostic("ASR CLI runtime ready.")
        publishDebug("runtime.prepare.cli_synced")
        return runtime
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
        let isFluidAudioRuntime = requestedModel?.runtime == .fluidAudio
        let installedNemoModelURL: URL? = {
            guard requestedModel?.runtime == .nemoSpeech,
                  let fileName = requestedModel?.localFileName,
                  let modelURL = try? VoiceModelInstaller.parakeetModelURL(fileName: fileName),
                  FileManager.default.fileExists(atPath: modelURL.path) else {
                return nil
            }
            return modelURL
        }()
        let usesManagedRuntime = isFluidAudioRuntime || installedNemoModelURL != nil

        let resolution: SpeechRuntimeConfigurationResolution
        let modelURL: URL
        let onPreparation: () -> Void

        if usesManagedRuntime, let expectedRuntime = requestedModel?.runtime {
            resolution = try configurationResolver.resolveManagedModel(
                options: options,
                runtimeMode: runtimeMode,
                expectedRuntime: expectedRuntime)
            if let installedNemoModelURL {
                modelURL = installedNemoModelURL
                onPreparation = {}
            } else {
                modelURL = try artifactLocator.resolve(
                    for: resolution.modelDescriptor,
                    modelFileName: resolution.modelFileName)
                onPreparation = { [publishStatus, publishDiagnostic] in
                    publishStatus(.preparingSpeechModel, sessionID)
                    publishDiagnostic(
                        "Preparing speech model for the Neural Engine. The first preparation can take several minutes.")
                }
            }
        } else {
            let runtime = try await prepareInstalledRuntime()
            var availableModelFiles = try installedWhisperModelFileNames(
                in: runtime.modelsDirectoryURL)
            if let parakeetModel = try? VoiceModelInstaller.parakeetModelURL(
                fileName: "parakeet-tdt-0.6b-v3.q8_0.gguf"),
                FileManager.default.fileExists(atPath: parakeetModel.path) {
                availableModelFiles.insert(parakeetModel.lastPathComponent)
            }
            resolution = try configurationResolver.resolve(
                options: options,
                runtimeMode: runtimeMode,
                runtime: runtime,
                availableModelFiles: availableModelFiles)
            modelURL = try artifactLocator.resolve(
                for: resolution.modelDescriptor,
                modelFileName: resolution.modelFileName,
                whisperModelsDirectoryURL: runtime.modelsDirectoryURL)
            onPreparation = {}
        }

        let didPrepare = try await prepareSpeechEngine(
            descriptor: resolution.modelDescriptor,
            modelURL: modelURL,
            configuration: resolution.asrConfiguration,
            sessionID: sessionID,
            onPreparation: onPreparation)
        guard didPrepare else {
            if !usesManagedRuntime {
                publishDebug("engine.configure.reuse model=\(modelURL.lastPathComponent)")
            }
            return
        }
        guard !usesManagedRuntime else { return }
        publishDebug(
            "engine.configure.loaded model=\(modelURL.lastPathComponent) latency=\(resolution.asrConfiguration.latencyProfile.rawValue) threads=\(resolution.asrConfiguration.threadCount) beam=\(resolution.asrConfiguration.beamSize) chunkMs=\(resolution.asrConfiguration.chunkMilliseconds)")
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

    private func installedWhisperModelFileNames(in directoryURL: URL) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        return Set(files.filter { $0.pathExtension.lowercased() == "bin" }.map(\.lastPathComponent))
    }
}
