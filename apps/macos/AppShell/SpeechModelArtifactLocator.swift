import ASRCore
import Foundation

enum SpeechModelArtifactLocatorError: LocalizedError {
    case missingModelFileName(modelID: String)

    var errorDescription: String? {
        switch self {
        case .missingModelFileName(let modelID):
            return "Für das lokale Speech-Modell \(modelID) ist kein installierter Dateiname hinterlegt."
        }
    }
}

/// The catalog descriptor and exact artifact URL selected for an ASR model request.
struct SpeechModelArtifactResolution: Equatable {
    let modelDescriptor: VoiceModelDescriptor
    let modelFileName: String
    let artifactURL: URL
}

struct SpeechModelArtifactLocator: Sendable {
    typealias WhisperModelsDirectoryProvider = @Sendable () throws -> URL
    typealias ManagedModelURLProvider = @Sendable (String) throws -> URL

    private let whisperModelsDirectoryProvider: WhisperModelsDirectoryProvider
    private let installedWhisperModelsDirectoryProvider: WhisperModelsDirectoryProvider
    private let parakeetModelURLProvider: ManagedModelURLProvider
    private let nativeModelURLProvider: ManagedModelURLProvider

    init() {
        self.init(
            whisperModelsDirectoryProvider: {
                try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
                    bundle: .main,
                    appName: "WisprLocal").modelsDirectoryURL
            },
            installedWhisperModelsDirectoryProvider: {
                try FileManager.default.url(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: false)
                    .appendingPathComponent("WisprLocal", isDirectory: true)
                    .appendingPathComponent("runtime", isDirectory: true)
                    .appendingPathComponent("models", isDirectory: true)
            },
            parakeetModelURLProvider: { try VoiceModelInstaller.parakeetModelURL(fileName: $0) },
            nativeModelURLProvider: { try VoiceModelInstaller.nativeModelURL(modelID: $0) })
    }

    init(
        whisperModelsDirectoryProvider: @escaping WhisperModelsDirectoryProvider,
        parakeetModelURLProvider: @escaping ManagedModelURLProvider,
        nativeModelURLProvider: @escaping ManagedModelURLProvider
    ) {
        self.init(
            whisperModelsDirectoryProvider: whisperModelsDirectoryProvider,
            installedWhisperModelsDirectoryProvider: whisperModelsDirectoryProvider,
            parakeetModelURLProvider: parakeetModelURLProvider,
            nativeModelURLProvider: nativeModelURLProvider)
    }

    private init(
        whisperModelsDirectoryProvider: @escaping WhisperModelsDirectoryProvider,
        installedWhisperModelsDirectoryProvider: @escaping WhisperModelsDirectoryProvider,
        parakeetModelURLProvider: @escaping ManagedModelURLProvider,
        nativeModelURLProvider: @escaping ManagedModelURLProvider
    ) {
        self.whisperModelsDirectoryProvider = whisperModelsDirectoryProvider
        self.installedWhisperModelsDirectoryProvider = installedWhisperModelsDirectoryProvider
        self.parakeetModelURLProvider = parakeetModelURLProvider
        self.nativeModelURLProvider = nativeModelURLProvider
    }

    func resolveInstalledArtifact(for descriptor: VoiceModelDescriptor) throws -> URL {
        try resolve(
            for: descriptor,
            modelFileName: descriptor.localFileName,
            whisperModelsDirectoryURLProvider: installedWhisperModelsDirectoryProvider)
    }

    func resolve(for descriptor: VoiceModelDescriptor) throws -> URL {
        try resolve(for: descriptor, modelFileName: descriptor.localFileName)
    }

    func resolve(for descriptor: VoiceModelDescriptor, modelFileName: String?) throws -> URL {
        try resolveArtifact(
            for: descriptor,
            modelFileName: modelFileName).artifactURL
    }

    func resolveArtifact(
        for descriptor: VoiceModelDescriptor,
        modelFileName: String?
    ) throws -> SpeechModelArtifactResolution {
        let resolvedFileName = try requiredModelFileName(
            for: descriptor,
            modelFileName: modelFileName)
        let artifactURL = try resolve(
            for: descriptor,
            modelFileName: resolvedFileName,
            whisperModelsDirectoryURLProvider: whisperModelsDirectoryProvider)
        return SpeechModelArtifactResolution(
            modelDescriptor: descriptor,
            modelFileName: resolvedFileName,
            artifactURL: artifactURL)
    }

    func installedRevision(for descriptor: VoiceModelDescriptor) throws -> String? {
        try installedRevision(for: resolveArtifact(
            for: descriptor,
            modelFileName: descriptor.localFileName))
    }

    func installedRevision(for artifact: SpeechModelArtifactResolution) throws -> String? {
        let descriptor = artifact.modelDescriptor
        let isDirectory: Bool
        switch descriptor.runtime {
        case .fluidAudio:
            isDirectory = true
        case .whisperCpp, .nemoSpeech:
            isDirectory = false
        case .unsupported, .unregistered:
            return nil
        }
        return try VoiceModelArtifactProvenanceStore.read(
            for: descriptor.id,
            runtimeID: descriptor.runtimeID ?? runtimeIdentifier(for: descriptor.runtime),
            artifactURL: artifact.artifactURL,
            isDirectory: isDirectory)?.snapshotRevision
    }

    func resolve(
        for descriptor: VoiceModelDescriptor,
        modelFileName: String?,
        whisperModelsDirectoryURL: URL
    ) throws -> URL {
        try resolveArtifact(
            for: descriptor,
            modelFileName: modelFileName,
            whisperModelsDirectoryURL: whisperModelsDirectoryURL).artifactURL
    }

    func resolveArtifact(
        for descriptor: VoiceModelDescriptor,
        modelFileName: String?,
        whisperModelsDirectoryURL: URL
    ) throws -> SpeechModelArtifactResolution {
        let resolvedFileName = try requiredModelFileName(
            for: descriptor,
            modelFileName: modelFileName)
        let artifactURL = try resolve(
            for: descriptor,
            modelFileName: resolvedFileName,
            whisperModelsDirectoryURLProvider: { whisperModelsDirectoryURL })
        return SpeechModelArtifactResolution(
            modelDescriptor: descriptor,
            modelFileName: resolvedFileName,
            artifactURL: artifactURL)
    }

    private func requiredModelFileName(
        for descriptor: VoiceModelDescriptor,
        modelFileName: String?
    ) throws -> String {
        switch descriptor.runtime {
        case .fluidAudio:
            return modelFileName ?? descriptor.id
        case .whisperCpp, .nemoSpeech:
            guard let modelFileName, !modelFileName.isEmpty else {
                throw SpeechModelArtifactLocatorError.missingModelFileName(modelID: descriptor.id)
            }
            return modelFileName
        case .unsupported(let runtimeID):
            throw ASREngineError.backendUnavailable(
                "Das Speech-Runtime \(runtimeID) für Modell \(descriptor.id) wird nicht unterstützt.")
        case .unregistered:
            throw ASREngineError.backendUnavailable(
                "Für Speech-Modell \(descriptor.id) ist keine lokale Runtime registriert.")
        }
    }

    private func resolve(
        for descriptor: VoiceModelDescriptor,
        modelFileName: String?,
        whisperModelsDirectoryURLProvider: WhisperModelsDirectoryProvider
    ) throws -> URL {
        switch descriptor.runtime {
        case .nemoSpeech:
            guard let modelFileName, !modelFileName.isEmpty else {
                throw SpeechModelArtifactLocatorError.missingModelFileName(modelID: descriptor.id)
            }
            return try parakeetModelURLProvider(modelFileName)
        case .fluidAudio:
            return try nativeModelURLProvider(descriptor.id)
        case .whisperCpp:
            guard let modelFileName, !modelFileName.isEmpty else {
                throw SpeechModelArtifactLocatorError.missingModelFileName(modelID: descriptor.id)
            }
            return try whisperModelsDirectoryURLProvider().appendingPathComponent(modelFileName)
        case .unsupported(let runtimeID):
            throw ASREngineError.backendUnavailable(
                "Das Speech-Runtime \(runtimeID) für Modell \(descriptor.id) wird nicht unterstützt.")
        case .unregistered:
            throw ASREngineError.backendUnavailable(
                "Für Speech-Modell \(descriptor.id) ist keine lokale Runtime registriert.")
        }
    }

    private func runtimeIdentifier(for runtime: VoiceModelRuntime) -> String {
        switch runtime {
        case .whisperCpp: return "whisper.cpp"
        case .fluidAudio: return "fluidAudio"
        case .nemoSpeech: return "nemo-speech"
        case .unregistered: return "unregistered"
        case .unsupported(let runtimeID): return runtimeID
        }
    }
}
