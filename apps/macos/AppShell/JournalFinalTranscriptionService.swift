import ASRCore
import AudioCore
import Foundation

struct JournalFinalTranscriptionService {
    func transcribe(
        engine: any SpeechRecognitionEngine,
        journalURL: URL,
        confirmedSampleCount: Int64,
        temporaryWAVURL: URL,
        audioConfiguration: AudioProcessingConfiguration,
        asrConfiguration: ASRConfig
    ) async throws -> FinalTranscript {
        try await engine.finishStreamingForFileTranscription()
        try PCMJournalWAVConverter.convert(
            journalURL: journalURL,
            sampleCount: confirmedSampleCount,
            destinationURL: temporaryWAVURL,
            audioConfiguration: audioConfiguration,
            encoding: .float32)
        return try await engine.transcribeFile(
            url: temporaryWAVURL,
            configuration: engine.finalTranscriptionConfiguration(for: asrConfiguration))
    }
}
