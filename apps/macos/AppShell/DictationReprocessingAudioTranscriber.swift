import ASRCore
import DictationOrchestrationCore
import Foundation
import JobPersistence

protocol DictationReprocessingAudioTranscribing: Sendable {
    func transcribe(
        configuration: DictationConfigurationSnapshot,
        audioURL: URL
    ) async throws -> FinalTranscript
}

final class DictationReprocessingAudioTranscriber: DictationReprocessingAudioTranscribing {
    typealias Operation = @Sendable (DictationConfigurationSnapshot, URL) async throws -> FinalTranscript

    private let speechModelArtifactLocator: SpeechModelArtifactLocator
    private let operation: Operation?

    init(
        speechModelArtifactLocator: SpeechModelArtifactLocator,
        operation: Operation?
    ) {
        self.speechModelArtifactLocator = speechModelArtifactLocator
        self.operation = operation
    }

    func transcribe(
        configuration snapshot: DictationConfigurationSnapshot,
        audioURL: URL
    ) async throws -> FinalTranscript {
        if let operation {
            return try await operation(snapshot, audioURL)
        }

        guard let descriptor = LocalVoiceModelCatalog.model(id: snapshot.modelID, includeParakeet: true),
              descriptor.providerID == snapshot.modelProviderID,
              let modelFileName = descriptor.localFileName else {
            throw JobPersistenceError.invalidData(
                "Das gespeicherte Sprachmodell \(snapshot.modelID) ist nicht mehr im Modellkatalog verfügbar.")
        }
        let artifact = try speechModelArtifactLocator.resolveArtifact(
            for: descriptor,
            modelFileName: modelFileName)
        let modelURL = artifact.artifactURL
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw ASREngineError.modelNotLoaded
        }
        let installedRevision = try speechModelArtifactLocator.installedRevision(for: artifact)
        guard Self.isCompatibleRevision(saved: snapshot.modelRevision, installed: installedRevision) else {
            throw JobPersistenceError.invalidData(
                "Die Modellrevision hat sich geändert. Bitte mit den aktuellen Einstellungen erneut transkribieren.")
        }
        let configuration = try SnapshotASRConfigurationResolver().resolve(
            snapshot: snapshot,
            modelDescriptor: descriptor)
        let engine = try SpeechRecognitionEngineFactory.make(for: descriptor)
        defer { engine.releaseResources() }
        try await engine.prepare(modelAt: modelURL, config: configuration)
        try Task.checkCancellation()
        return try await engine.transcribeFile(url: audioURL, configuration: configuration)
    }

    static func isCompatibleRevision(saved: String?, installed: String?) -> Bool {
        guard let saved else { return true }
        return saved == installed
    }
}
