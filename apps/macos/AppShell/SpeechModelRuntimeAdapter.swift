import ASRCore
import Foundation

/// Mode-independent model identity and exact artifact selected by a runtime adapter.
struct SpeechModelRuntimeResolution {
    let sessionID: UUID
    let options: DictationStartOptions
    let artifact: SpeechModelArtifactResolution
    let configurationPolicy: SpeechRuntimeConfigurationPolicy
    let usesManagedRuntime: Bool
    let onPreparation: () -> Void
}

/// Same authoritative model facts whether engine configuration loaded or reused the engine.
struct SpeechEngineConfigurationResult {
    let resolvedModel: SpeechModelRuntimeResolution
    let asrConfiguration: ASRConfig
    let didPrepareEngine: Bool
}

struct SpeechModelRuntimeAdapterRequest {
    let options: DictationStartOptions
    let sessionID: UUID
    let requestedModel: VoiceModelDescriptor?
    let unavailableModelIDs: Set<String>
}

/// Runtime-specific resolution contract. Implementations resolve a model configuration and
/// artifact; the coordinator owns the shared load, reuse, callback, and cancellation path.
protocol SpeechModelRuntimeAdapting {
    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechModelRuntimeResolution
}

protocol WhisperCLIRuntimePreparing {
    func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime
}

/// Installed NeMo is optional: when its artifact is absent the registry delegates to Whisper CLI.
protocol InstalledNemoSpeechModelRuntimeAdapting: SpeechModelRuntimeAdapting {
    func resolveIfInstalled(
        _ request: SpeechModelRuntimeAdapterRequest
    ) throws -> SpeechModelRuntimeResolution?
}

/// Explicit runtime registry. Every runtime case is deliberately mapped so newly added cases
/// require a compile-time decision here instead of inheriting a broad fallback branch.
struct SpeechModelRuntimeAdapterRegistry {
    typealias InstalledNemoModelURLProvider = (String) -> URL?
    typealias NemoRuntimeAvailabilityProvider = () -> Bool

    private let fluid: any SpeechModelRuntimeAdapting
    private let nemo: any InstalledNemoSpeechModelRuntimeAdapting
    private let whisperCLI: any SpeechModelRuntimeAdapting & WhisperCLIRuntimePreparing
    private let configurationResolver: SpeechRuntimeConfigurationResolver

    init(
        configurationResolver: SpeechRuntimeConfigurationResolver,
        artifactLocator: SpeechModelArtifactLocator,
        bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator,
        installedNemoModelURLProvider: @escaping InstalledNemoModelURLProvider,
        nemoRuntimeIsAvailable: @escaping NemoRuntimeAvailabilityProvider,
        publishStatus: @escaping @Sendable (DictationRuntimeStatus, UUID) -> Void,
        publishDiagnostic: @escaping @Sendable (String) -> Void,
        publishDebug: @escaping @Sendable (String) -> Void
    ) {
        self.configurationResolver = configurationResolver
        fluid = FluidSpeechModelRuntimeAdapter(
            configurationResolver: configurationResolver,
            artifactLocator: artifactLocator,
            publishStatus: publishStatus,
            publishDiagnostic: publishDiagnostic)
        nemo = InstalledNemoSpeechModelRuntimeAdapter(
            configurationResolver: configurationResolver,
            artifactLocator: artifactLocator,
            nemoRuntimeIsAvailable: nemoRuntimeIsAvailable)
        whisperCLI = WhisperCLISpeechModelRuntimeAdapter(
            configurationResolver: configurationResolver,
            artifactLocator: artifactLocator,
            bundledRuntimeCoordinator: bundledRuntimeCoordinator,
            installedNemoModelURLProvider: installedNemoModelURLProvider,
            nemoRuntimeIsAvailable: nemoRuntimeIsAvailable,
            publishDiagnostic: publishDiagnostic,
            publishDebug: publishDebug)
    }

    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechModelRuntimeResolution {
        guard !request.unavailableModelIDs.contains(request.options.selectedVoiceModelID)
                || request.requestedModel?.runtime == .whisperCpp
                || request.requestedModel?.runtime == .nemoSpeech
        else {
            throw ASREngineError.backendUnavailable(
                "The selected speech model is being removed and no compatible fallback is available.")
        }
        switch request.requestedModel?.runtime {
        case .fluidAudio:
            return try await fluid.resolve(request)
        case .nemoSpeech:
            if let preparation = try nemo.resolveIfInstalled(request) {
                return preparation
            }
            return try await whisperCLI.resolve(request)
        case .whisperCpp, nil:
            return try await whisperCLI.resolve(request)
        case .unsupported(let runtimeID):
            throw ASREngineError.backendUnavailable(
                "The selected speech model uses unsupported runtime \(runtimeID).")
        case .unregistered:
            throw ASREngineError.backendUnavailable(
                "The selected speech model has no registered runtime adapter.")
        }
    }

    func configure(
        resolvedModel: SpeechModelRuntimeResolution,
        runtimeMode: DictationMode
    ) -> SpeechRuntimeConfigurationResolution {
        configurationResolver.configure(
            selection: SpeechRuntimeModelSelection(
                modelDescriptor: resolvedModel.artifact.modelDescriptor,
                modelFileName: resolvedModel.artifact.modelFileName),
                options: resolvedModel.options,
            runtimeMode: runtimeMode,
            policy: resolvedModel.configurationPolicy)
    }

    func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime {
        try await whisperCLI.prepareInstalledRuntime()
    }
}

private struct FluidSpeechModelRuntimeAdapter: SpeechModelRuntimeAdapting {
    let configurationResolver: SpeechRuntimeConfigurationResolver
    let artifactLocator: SpeechModelArtifactLocator
    let publishStatus: @Sendable (DictationRuntimeStatus, UUID) -> Void
    let publishDiagnostic: @Sendable (String) -> Void

    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechModelRuntimeResolution {
        let selection = try configurationResolver.resolveManagedModel(
            options: request.options,
            expectedRuntime: .fluidAudio,
            unavailableModelIDs: request.unavailableModelIDs)
        let artifact = try artifactLocator.resolveArtifact(
            for: selection.modelDescriptor,
            modelFileName: selection.modelFileName)
        return SpeechModelRuntimeResolution(
            sessionID: request.sessionID,
            options: request.options,
            artifact: artifact,
            configurationPolicy: .managed,
            usesManagedRuntime: true,
            onPreparation: { [publishStatus, publishDiagnostic] in
                publishStatus(.preparingSpeechModel, request.sessionID)
                publishDiagnostic(
                    "Preparing speech model for the Neural Engine. The first preparation can take several minutes.")
            })
    }
}

private struct InstalledNemoSpeechModelRuntimeAdapter: InstalledNemoSpeechModelRuntimeAdapting {
    let configurationResolver: SpeechRuntimeConfigurationResolver
    let artifactLocator: SpeechModelArtifactLocator
    let nemoRuntimeIsAvailable: SpeechModelRuntimeAdapterRegistry.NemoRuntimeAvailabilityProvider

    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechModelRuntimeResolution {
        guard let preparation = try resolveIfInstalled(request) else {
            throw ASREngineError.modelNotLoaded
        }
        return preparation
    }

    func resolveIfInstalled(
        _ request: SpeechModelRuntimeAdapterRequest
    ) throws -> SpeechModelRuntimeResolution? {
        guard nemoRuntimeIsAvailable() else { return nil }
        guard let requestedModel = request.requestedModel,
              let fileName = requestedModel.localFileName else {
            return nil
        }
        guard !request.unavailableModelIDs.contains(requestedModel.id) else { return nil }
        let requestedArtifact = try artifactLocator.resolveArtifact(
            for: requestedModel,
            modelFileName: fileName)
        guard FileManager.default.fileExists(atPath: requestedArtifact.artifactURL.path) else {
            return nil
        }
        let selection = try configurationResolver.resolveManagedModel(
            options: request.options,
            expectedRuntime: .nemoSpeech,
            unavailableModelIDs: request.unavailableModelIDs)
        let artifact = SpeechModelArtifactResolution(
            modelDescriptor: selection.modelDescriptor,
            modelFileName: selection.modelFileName,
            artifactURL: requestedArtifact.artifactURL)
        return SpeechModelRuntimeResolution(
            sessionID: request.sessionID,
            options: request.options,
            artifact: artifact,
            configurationPolicy: .managed,
            usesManagedRuntime: true,
            onPreparation: {})
    }
}

private struct WhisperCLISpeechModelRuntimeAdapter: SpeechModelRuntimeAdapting, WhisperCLIRuntimePreparing {
    let configurationResolver: SpeechRuntimeConfigurationResolver
    let artifactLocator: SpeechModelArtifactLocator
    let bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator
    let installedNemoModelURLProvider: SpeechModelRuntimeAdapterRegistry.InstalledNemoModelURLProvider
    let nemoRuntimeIsAvailable: SpeechModelRuntimeAdapterRegistry.NemoRuntimeAvailabilityProvider
    let publishDiagnostic: @Sendable (String) -> Void
    let publishDebug: @Sendable (String) -> Void

    func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime {
        let runtime = try await bundledRuntimeCoordinator.prepare()
        publishDiagnostic("ASR CLI runtime ready.")
        publishDebug("runtime.prepare.cli_synced")
        return runtime
    }

    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechModelRuntimeResolution {
        let runtime = try await prepareInstalledRuntime()

        var availableModelFiles = try installedWhisperModelFileNames(
            in: runtime.modelsDirectoryURL)
        if nemoRuntimeIsAvailable(),
           let parakeetModel = installedNemoModelURLProvider(
            "parakeet-tdt-0.6b-v3.q8_0.gguf"),
            FileManager.default.fileExists(atPath: parakeetModel.path) {
            availableModelFiles.insert(parakeetModel.lastPathComponent)
        }
        for unavailableModelID in request.unavailableModelIDs {
            guard let descriptor = LocalVoiceModelCatalog.model(
                id: unavailableModelID,
                includeParakeet: true),
                let fileName = descriptor.localFileName else { continue }
            availableModelFiles.remove(fileName)
        }
        let selection = try configurationResolver.resolve(
            options: request.options,
            runtime: runtime,
            availableModelFiles: availableModelFiles)
        let artifact = try artifactLocator.resolveArtifact(
            for: selection.modelDescriptor,
            modelFileName: selection.modelFileName,
            whisperModelsDirectoryURL: runtime.modelsDirectoryURL)
        return SpeechModelRuntimeResolution(
            sessionID: request.sessionID,
            options: request.options,
            artifact: artifact,
            configurationPolicy: .whisperCLI,
            usesManagedRuntime: false,
            onPreparation: {})
    }

    private func installedWhisperModelFileNames(in directoryURL: URL) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        return Set(files.filter { $0.pathExtension.lowercased() == "bin" }.map(\.lastPathComponent))
    }
}
