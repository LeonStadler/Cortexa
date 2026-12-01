import ASRCore
import Foundation

/// A resolved model artifact and configuration, ready for shared engine preparation.
struct SpeechEnginePreparation {
    let resolution: SpeechRuntimeConfigurationResolution
    let modelURL: URL
    let usesManagedRuntime: Bool
    let onPreparation: () -> Void
}

struct SpeechModelRuntimeAdapterRequest {
    let options: DictationStartOptions
    let runtimeMode: DictationMode
    let sessionID: UUID
    let requestedModel: VoiceModelDescriptor?
}

/// Runtime-specific resolution contract. Implementations resolve a model configuration and
/// artifact; the coordinator owns the shared load, reuse, callback, and cancellation path.
protocol SpeechModelRuntimeAdapting {
    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechEnginePreparation
}

protocol WhisperCLIRuntimePreparing {
    func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime
}

/// Installed NeMo is optional: when its artifact is absent the registry delegates to Whisper CLI.
protocol InstalledNemoSpeechModelRuntimeAdapting: SpeechModelRuntimeAdapting {
    func resolveIfInstalled(
        _ request: SpeechModelRuntimeAdapterRequest
    ) throws -> SpeechEnginePreparation?
}

/// Explicit runtime registry. Every runtime case is deliberately mapped so newly added cases
/// require a compile-time decision here instead of inheriting a broad fallback branch.
struct SpeechModelRuntimeAdapterRegistry {
    typealias InstalledNemoModelURLProvider = (String) -> URL?

    private let fluid: any SpeechModelRuntimeAdapting
    private let nemo: any InstalledNemoSpeechModelRuntimeAdapting
    private let whisperCLI: any SpeechModelRuntimeAdapting & WhisperCLIRuntimePreparing

    init(
        configurationResolver: SpeechRuntimeConfigurationResolver,
        artifactLocator: SpeechModelArtifactLocator,
        bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator,
        installedNemoModelURLProvider: @escaping InstalledNemoModelURLProvider,
        publishStatus: @escaping @Sendable (DictationRuntimeStatus, UUID) -> Void,
        publishDiagnostic: @escaping @Sendable (String) -> Void,
        publishDebug: @escaping @Sendable (String) -> Void
    ) {
        fluid = FluidSpeechModelRuntimeAdapter(
            configurationResolver: configurationResolver,
            artifactLocator: artifactLocator,
            publishStatus: publishStatus,
            publishDiagnostic: publishDiagnostic)
        nemo = InstalledNemoSpeechModelRuntimeAdapter(
            configurationResolver: configurationResolver,
            installedModelURLProvider: installedNemoModelURLProvider)
        whisperCLI = WhisperCLISpeechModelRuntimeAdapter(
            configurationResolver: configurationResolver,
            artifactLocator: artifactLocator,
            bundledRuntimeCoordinator: bundledRuntimeCoordinator,
            installedNemoModelURLProvider: installedNemoModelURLProvider,
            publishDiagnostic: publishDiagnostic,
            publishDebug: publishDebug)
    }

    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechEnginePreparation {
        switch request.requestedModel?.runtime {
        case .fluidAudio:
            return try await fluid.resolve(request)
        case .nemoSpeech:
            if let preparation = try nemo.resolveIfInstalled(request) {
                return preparation
            }
            return try await whisperCLI.resolve(request)
        case .whisperCpp, .unsupported, .unregistered, nil:
            return try await whisperCLI.resolve(request)
        }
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
    ) async throws -> SpeechEnginePreparation {
        let resolution = try configurationResolver.resolveManagedModel(
            options: request.options,
            runtimeMode: request.runtimeMode,
            expectedRuntime: .fluidAudio)
        let modelURL = try artifactLocator.resolve(
            for: resolution.modelDescriptor,
            modelFileName: resolution.modelFileName)
        return SpeechEnginePreparation(
            resolution: resolution,
            modelURL: modelURL,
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
    let installedModelURLProvider: SpeechModelRuntimeAdapterRegistry.InstalledNemoModelURLProvider

    func resolve(
        _ request: SpeechModelRuntimeAdapterRequest
    ) async throws -> SpeechEnginePreparation {
        guard let preparation = try resolveIfInstalled(request) else {
            throw ASREngineError.modelNotLoaded
        }
        return preparation
    }

    func resolveIfInstalled(
        _ request: SpeechModelRuntimeAdapterRequest
    ) throws -> SpeechEnginePreparation? {
        guard let fileName = request.requestedModel?.localFileName,
              let modelURL = installedModelURLProvider(fileName),
              FileManager.default.fileExists(atPath: modelURL.path) else {
            return nil
        }
        let resolution = try configurationResolver.resolveManagedModel(
            options: request.options,
            runtimeMode: request.runtimeMode,
            expectedRuntime: .nemoSpeech)
        return SpeechEnginePreparation(
            resolution: resolution,
            modelURL: modelURL,
            usesManagedRuntime: true,
            onPreparation: {})
    }
}

private struct WhisperCLISpeechModelRuntimeAdapter: SpeechModelRuntimeAdapting, WhisperCLIRuntimePreparing {
    let configurationResolver: SpeechRuntimeConfigurationResolver
    let artifactLocator: SpeechModelArtifactLocator
    let bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator
    let installedNemoModelURLProvider: SpeechModelRuntimeAdapterRegistry.InstalledNemoModelURLProvider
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
    ) async throws -> SpeechEnginePreparation {
        let runtime = try await prepareInstalledRuntime()

        var availableModelFiles = try installedWhisperModelFileNames(
            in: runtime.modelsDirectoryURL)
        if let parakeetModel = installedNemoModelURLProvider(
            "parakeet-tdt-0.6b-v3.q8_0.gguf"),
            FileManager.default.fileExists(atPath: parakeetModel.path) {
            availableModelFiles.insert(parakeetModel.lastPathComponent)
        }
        let resolution = try configurationResolver.resolve(
            options: request.options,
            runtimeMode: request.runtimeMode,
            runtime: runtime,
            availableModelFiles: availableModelFiles)
        let modelURL = try artifactLocator.resolve(
            for: resolution.modelDescriptor,
            modelFileName: resolution.modelFileName,
            whisperModelsDirectoryURL: runtime.modelsDirectoryURL)
        return SpeechEnginePreparation(
            resolution: resolution,
            modelURL: modelURL,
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
