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

struct SpeechModelArtifactLocator {
    typealias WhisperModelsDirectoryProvider = () throws -> URL
    typealias ManagedModelURLProvider = (String) throws -> URL

    private let whisperModelsDirectoryProvider: WhisperModelsDirectoryProvider
    private let parakeetModelURLProvider: ManagedModelURLProvider
    private let nativeModelURLProvider: ManagedModelURLProvider

    init() {
        self.init(
            whisperModelsDirectoryProvider: {
                try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
                    bundle: .main,
                    appName: "WisprLocal").modelsDirectoryURL
            },
            parakeetModelURLProvider: { try VoiceModelInstaller.parakeetModelURL(fileName: $0) },
            nativeModelURLProvider: { try VoiceModelInstaller.nativeModelURL(modelID: $0) })
    }

    init(
        whisperModelsDirectoryProvider: @escaping WhisperModelsDirectoryProvider,
        parakeetModelURLProvider: @escaping ManagedModelURLProvider,
        nativeModelURLProvider: @escaping ManagedModelURLProvider
    ) {
        self.whisperModelsDirectoryProvider = whisperModelsDirectoryProvider
        self.parakeetModelURLProvider = parakeetModelURLProvider
        self.nativeModelURLProvider = nativeModelURLProvider
    }

    func resolve(for descriptor: VoiceModelDescriptor) throws -> URL {
        try resolve(for: descriptor, modelFileName: descriptor.localFileName)
    }

    func resolve(for descriptor: VoiceModelDescriptor, modelFileName: String?) throws -> URL {
        try resolve(
            for: descriptor,
            modelFileName: modelFileName,
            whisperModelsDirectoryURLProvider: whisperModelsDirectoryProvider)
    }

    func resolve(
        for descriptor: VoiceModelDescriptor,
        modelFileName: String?,
        whisperModelsDirectoryURL: URL
    ) throws -> URL {
        try resolve(
            for: descriptor,
            modelFileName: modelFileName,
            whisperModelsDirectoryURLProvider: { whisperModelsDirectoryURL })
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
}
