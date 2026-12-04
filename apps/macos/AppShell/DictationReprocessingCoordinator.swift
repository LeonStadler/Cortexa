import AIProcessingCore
import ASRCore
import AudioCore
import DictationOrchestrationCore
import Foundation
import JobPersistence
import SnippetCore

final class DictationReprocessingCoordinator: @unchecked Sendable {
    typealias Operation = @Sendable (UUID) async throws -> Void
    typealias AudioTranscriptionOperation = DictationReprocessingAudioTranscriber.Operation
    typealias AIServiceProvider = @Sendable () throws -> AIProcessingService
    typealias FinalTranscriptPublisher = @Sendable (FinalTranscriptEvent) -> Void
    typealias DiagnosticPublisher = @Sendable (String) -> Void
    typealias ProcessingOutcomePublisher = @Sendable (AIProcessingOutcome) -> Void

    private let lock = NSLock()
    private let jobStore: any DictationReprocessingJobStoring
    private let audioArtifacts: any AudioJournalArtifactAccessing
    private let audioTranscriber: DictationReprocessingAudioTranscribing
    private let textProcessor: DictationTextProcessor
    private let textStage: DictationReprocessingTextStage
    private let publishFinalTranscript: FinalTranscriptPublisher
    private let publishDiagnostic: DiagnosticPublisher
    private let publishProcessingOutcome: ProcessingOutcomePublisher
    private let injectedOperation: Operation?
    private var activeJobIDValue: UUID?
    private var activeTaskValue: Task<Void, Error>?

    init(
        jobStore: any DictationReprocessingJobStoring,
        audioArtifacts: any AudioJournalArtifactAccessing,
        speechModelArtifactLocator: SpeechModelArtifactLocator,
        textProcessor: DictationTextProcessor,
        finalTextProcessing: any FinalTextProcessing,
        aiServiceProvider: @escaping AIServiceProvider,
        publishFinalTranscript: @escaping FinalTranscriptPublisher,
        publishDiagnostic: @escaping DiagnosticPublisher,
        publishProcessingOutcome: @escaping ProcessingOutcomePublisher,
        injectedOperation: Operation?,
        audioTranscriptionOperation: AudioTranscriptionOperation?
    ) {
        self.jobStore = jobStore
        self.audioArtifacts = audioArtifacts
        self.audioTranscriber = DictationReprocessingAudioTranscriber(
            speechModelArtifactLocator: speechModelArtifactLocator,
            operation: audioTranscriptionOperation)
        self.textProcessor = textProcessor
        self.textStage = DictationReprocessingTextStage(
            finalTextProcessing: finalTextProcessing,
            aiServiceProvider: aiServiceProvider)
        self.publishFinalTranscript = publishFinalTranscript
        self.publishDiagnostic = publishDiagnostic
        self.publishProcessingOutcome = publishProcessingOutcome
        self.injectedOperation = injectedOperation
    }

    private func withLock<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    var activeJobID: UUID? {
        withLock { activeJobIDValue }
    }

    var activeTask: Task<Void, Error>? {
        withLock { activeTaskValue }
    }

    var isRunning: Bool {
        withLock { activeTaskValue != nil }
    }

    func start(jobID: UUID) -> Task<Void, Error>? {
        withLock {
            guard activeTaskValue == nil else { return nil }
            activeJobIDValue = jobID
            let task = Task { [self] in
                defer { finish(jobID: jobID) }
                if let injectedOperation {
                    try await injectedOperation(jobID)
                    try Task.checkCancellation()
                    return
                }
                try await performReprocessing(jobID: jobID)
            }
            activeTaskValue = task
            return task
        }
    }

    func waitForCompletion(of task: Task<Void, Error>) async throws {
        try await withTaskCancellationHandler {
            if Task.isCancelled { task.cancel() }
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(jobID: UUID) {
        withLock {
            guard activeJobIDValue == jobID else { return }
            activeJobIDValue = nil
            activeTaskValue = nil
        }
    }

    private func performReprocessing(jobID: UUID) async throws {
        try Task.checkCancellation()
        let snapshot = try jobStore.loadReprocessingSnapshot(jobID: jobID)
        let job = snapshot.job
        let sourceAttempt = snapshot.sourceAttempt
        let audioURL = audioArtifacts.audioJournalURL(jobID: jobID)
        let temporaryWAVURL = audioArtifacts.temporaryFinalizationWAVURL(jobID: jobID)
        defer {
            do {
                try audioArtifacts.removeTemporaryFinalizationWAV(at: temporaryWAVURL)
            } catch {
                publishDiagnostic(
                    "Temporäre Reprocessing-Datei konnte nicht entfernt werden: \(error.localizedDescription)")
            }
        }

        let activeTranscript = snapshot.activeResult
        let savedASRTranscript = sourceAttempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
            ? sourceAttempt.asrTranscript
            : nil
        let canResumeTextProcessing = savedASRTranscript?.isEmpty == false
        let audioJournalReadLease = canResumeTextProcessing
            ? nil
            : try audioArtifacts.acquireAudioJournalReadLease(jobID: jobID)
        defer { audioJournalReadLease?.release() }
        try Task.checkCancellation()
        let hasConfirmedAudio: Bool
        if audioJournalReadLease != nil {
            hasConfirmedAudio = try audioArtifacts.hasConfirmedAudio(
                jobID: jobID,
                sampleCount: sourceAttempt.checkpointOffset)
        } else {
            hasConfirmedAudio = false
        }
        if !hasConfirmedAudio { audioJournalReadLease?.release() }
        let source: DictationReprocessingSource
        do {
            source = try DictationReprocessingSourcePolicy().select(
                savedASRTranscript: savedASRTranscript,
                hasConfirmedAudio: hasConfirmedAudio,
                hasCompatibleASRConfiguration: sourceAttempt.configuration.hasCompleteReprocessingOptions,
                activeResultTranscript: activeTranscript?.transcript,
                pipelineVersion: sourceAttempt.configuration.pipelineVersion)
        } catch DictationReprocessingSourceSelectionError.confirmedAudioHasNoCompatibleASRConfiguration {
            throw JobPersistenceError.invalidData(
                "Audio kann für dieses ältere Diktat nicht erneut transkribiert werden, weil die ursprünglichen Audio- und ASR-Einstellungen fehlen.")
        } catch DictationReprocessingSourceSelectionError.noRecoverableSource {
            throw JobPersistenceError.invalidData(
                "Für dieses Diktat sind weder bestätigtes Audio noch ein gespeichertes Transkript verfügbar.")
        }

        let startedAt = Date()
        let attempt = DictationProcessingAttempt(
            id: UUID(),
            jobID: jobID,
            pipeline: .reprocess,
            state: .running,
            configuration: sourceAttempt.configuration,
            createdAt: startedAt,
            updatedAt: startedAt,
            checkpointStage: reprocessingCheckpointStage(for: source),
            checkpointOffset: sourceAttempt.checkpointOffset,
            failureMessage: nil)
        try jobStore.beginReprocessingAttempt(attempt, updatedAt: startedAt)

        do {
            try Task.checkCancellation()
            if case .savedASRCheckpoint(let transcript) = source {
                try jobStore.saveReprocessingASRCheckpoint(
                    attemptID: attempt.id,
                    transcript: transcript,
                    recognizedLanguageCode: sourceAttempt.recognizedLanguageCode,
                    updatedAt: Date())
            }
            let recognition: FinalTranscript?
            var transcript: String
            let resultLanguageCode: String
            switch source {
            case .savedASRCheckpoint(let savedTranscript):
                recognition = nil
                transcript = textProcessor.normalize(savedTranscript)
                resultLanguageCode = sourceAttempt.recognizedLanguageCode ?? sourceAttempt.configuration.languageCode
            case .confirmedAudio:
                try PCMJournalWAVConverter.convert(
                    journalURL: audioURL,
                    sampleCount: sourceAttempt.checkpointOffset,
                    destinationURL: temporaryWAVURL,
                    audioConfiguration: AudioProcessingConfiguration(
                        inputLevelCompensationEnabled: sourceAttempt.configuration.audioProcessing.inputLevelCompensationEnabled,
                        silenceRemovalEnabled: sourceAttempt.configuration.audioProcessing.silenceRemovalEnabled,
                        dynamicNormalizationEnabled: sourceAttempt.configuration.audioProcessing.dynamicNormalizationEnabled,
                        noiseSuppressionLevel: sourceAttempt.configuration.audioProcessing.noiseSuppressionLevel),
                    encoding: .float32)
                audioJournalReadLease?.release()
                try Task.checkCancellation()
                let final = try await audioTranscriber.transcribe(
                    configuration: sourceAttempt.configuration,
                    audioURL: temporaryWAVURL)
                try jobStore.saveReprocessingASRCheckpoint(
                    attemptID: attempt.id,
                    transcript: final.text,
                    recognizedLanguageCode: final.language ?? sourceAttempt.configuration.languageCode,
                    updatedAt: Date())
                recognition = final
                transcript = textProcessor.normalize(final.text)
                resultLanguageCode = final.language ?? sourceAttempt.configuration.languageCode
            case .activeResult(let activeResultTranscript):
                recognition = nil
                transcript = textProcessor.normalize(activeResultTranscript)
                resultLanguageCode = sourceAttempt.configuration.languageCode
            }
            audioJournalReadLease?.release()
            try Task.checkCancellation()
            let snapshot = sourceAttempt.configuration
            let processed = try await textStage.process(
                text: transcript,
                configuration: snapshot)
            try Task.checkCancellation()
            transcript = processed.transcript
            guard !transcript.isEmpty else {
                throw JobPersistenceError.invalidData("Die Wiederverarbeitung ergab keinen Transkripttext.")
            }

            _ = try jobStore.appendReprocessingResult(
                jobID: jobID,
                attemptID: attempt.id,
                transcript: transcript,
                createdAt: Date())
            jobStore.applyAudioRetention(jobID: jobID) { [publishDiagnostic] error in
                publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
            }
            publishFinalTranscript(
                FinalTranscriptEvent(
                    text: transcript,
                    languageCode: recognition?.language ?? resultLanguageCode,
                    mode: sourceAttempt.pipeline == .live ? .streaming : .finalize,
                    deliveryOutcome: .historyOnlyNoTarget,
                    jobID: jobID))
            publishProcessingOutcome(
                processed.aiUnavailableReason.map {
                    .failedFallback(
                        text: processed.transcript,
                        modelID: snapshot.aiModelID,
                        reason: $0)
                } ?? processed.outcome)
        } catch {
            let wasCancelled = error is CancellationError || Task.isCancelled
            try jobStore.recordReprocessingFailure(
                job: job,
                attemptID: attempt.id,
                wasCancelled: wasCancelled,
                failureMessage: error.localizedDescription,
                updatedAt: Date())
            if wasCancelled { throw CancellationError() }
            throw error
        }
    }

    private func reprocessingCheckpointStage(for source: DictationReprocessingSource) -> String {
        switch source {
        case .savedASRCheckpoint:
            return DictationProcessingCheckpointStage.asrComplete.rawValue
        case .confirmedAudio:
            return DictationProcessingCheckpointStage.asr.rawValue
        case .activeResult:
            return DictationProcessingCheckpointStage.text.rawValue
        }
    }

}
