import ASRCore
import AudioCore
import Foundation
import JobPersistence

struct FinalizedDictationTranscript: Sendable, Equatable {
    let text: String
    let languageCode: String
}

final class FinalizeAudioCoordinator {
    typealias SessionValidator = (UUID) throws -> Void
    typealias ASRConfigurationProvider = () -> ASRConfig?
    typealias LanguageFallbackProvider = () -> String
    typealias DiagnosticPublisher = (String) -> Void

    private let durableJobCoordinator: DurableDictationJobCoordinator
    private let engineProvider: () throws -> any SpeechRecognitionEngine
    private let transcriptionService: JournalFinalTranscriptionService
    private let asrConfigurationProvider: ASRConfigurationProvider
    private let languageFallbackProvider: LanguageFallbackProvider
    private let sessionValidator: SessionValidator
    private let diagnosticPublisher: DiagnosticPublisher

    init(
        durableJobCoordinator: DurableDictationJobCoordinator,
        engineProvider: @escaping () throws -> any SpeechRecognitionEngine,
        transcriptionService: JournalFinalTranscriptionService,
        asrConfigurationProvider: @escaping ASRConfigurationProvider,
        languageFallbackProvider: @escaping LanguageFallbackProvider,
        sessionValidator: @escaping SessionValidator,
        diagnosticPublisher: @escaping DiagnosticPublisher
    ) {
        self.durableJobCoordinator = durableJobCoordinator
        self.engineProvider = engineProvider
        self.transcriptionService = transcriptionService
        self.asrConfigurationProvider = asrConfigurationProvider
        self.languageFallbackProvider = languageFallbackProvider
        self.sessionValidator = sessionValidator
        self.diagnosticPublisher = diagnosticPublisher
    }

    func finalize(sessionID: UUID) async throws -> FinalizedDictationTranscript {
        try await durableJobCoordinator.finishAudioJournal()
        try sessionValidator(sessionID)
        try durableJobCoordinator.transition(
            sessionID: sessionID,
            jobState: .processing,
            attemptState: .running,
            checkpointStage: DictationProcessingCheckpointStage.audioReady.rawValue,
            failureMessage: nil)

        guard let job = durableJobCoordinator.activeJob,
              let asrConfiguration = asrConfigurationProvider() else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let attempt = try job.repository.attempt(id: job.attemptID)
        let journalURL = durableJobCoordinator.audioJournalURL(jobID: job.jobID)
        let temporaryWAVURL = durableJobCoordinator.audioJournalDirectoryURL
            .appendingPathComponent("\(job.jobID.uuidString)-\(UUID().uuidString).wav", isDirectory: false)
        defer { removeTemporaryWAVIfPresent(temporaryWAVURL) }

        let savedAudio = attempt.configuration.audioProcessing
        let final = try await transcriptionService.transcribe(
            engine: try engineProvider(),
            journalURL: journalURL,
            confirmedSampleCount: attempt.checkpointOffset,
            temporaryWAVURL: temporaryWAVURL,
            audioConfiguration: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: savedAudio.inputLevelCompensationEnabled,
                silenceRemovalEnabled: savedAudio.silenceRemovalEnabled,
                dynamicNormalizationEnabled: savedAudio.dynamicNormalizationEnabled,
                noiseSuppressionLevel: savedAudio.noiseSuppressionLevel),
            asrConfiguration: asrConfiguration)

        try sessionValidator(sessionID)
        let detectedLanguageCode = resolvedLanguageCode(from: final)
        try durableJobCoordinator.persistASRCheckpoint(
            sessionID: sessionID,
            transcript: final.text,
            recognizedLanguageCode: detectedLanguageCode)
        return FinalizedDictationTranscript(text: final.text, languageCode: detectedLanguageCode)
    }

    private func resolvedLanguageCode(from transcript: FinalTranscript) -> String {
        let detectedLanguage = transcript.language?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let detectedLanguage, !detectedLanguage.isEmpty { return detectedLanguage }
        return languageFallbackProvider()
    }

    private func removeTemporaryWAVIfPresent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            diagnosticPublisher(
                "Temporäre Finalisierungsdatei konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }
}
