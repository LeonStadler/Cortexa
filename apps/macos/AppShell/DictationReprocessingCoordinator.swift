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
        var createdTemporaryWAV = false
        defer {
            if createdTemporaryWAV { do {
                try audioArtifacts.removeTemporaryFinalizationWAV(at: temporaryWAVURL)
            } catch {
                publishDiagnostic(
                    "Temporäre Reprocessing-Datei konnte nicht entfernt werden: \(error.localizedDescription)")
            } }
        }

        let activeTranscript = snapshot.activeResult
        let boundResult: DictationResultRevision?
        if sourceAttempt.sourceResultRevisionID != nil {
            guard let result = snapshot.boundResult else {
                throw JobPersistenceError.invalidData("Die gebundene Quellrevision wurde gelöscht.")
            }
            boundResult = result
        } else {
            boundResult = nil
        }
        let savedASRTranscript = sourceAttempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
            ? sourceAttempt.asrTranscript
            : nil
        let canResumeTextProcessing = boundResult != nil || savedASRTranscript?.isEmpty == false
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
            if let boundResult {
                source = .activeResult(transcript: boundResult.transcript)
            } else {
                source = try DictationReprocessingSourcePolicy().select(
                    savedASRTranscript: savedASRTranscript,
                    hasConfirmedAudio: hasConfirmedAudio,
                    hasCompatibleASRConfiguration: sourceAttempt.configuration.hasCompleteReprocessingOptions,
                    activeResultTranscript: activeTranscript?.transcript,
                    pipelineVersion: sourceAttempt.configuration.pipelineVersion)
            }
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
        var checkpointedAttempt = attempt
        if case .activeResult = source {
            checkpointedAttempt.sourceResultRevisionID = boundResult?.id ?? activeTranscript?.id
        }
        if case .savedASRCheckpoint(let transcript) = source {
            checkpointedAttempt.asrTranscript = transcript
            checkpointedAttempt.recognizedLanguageCode = sourceAttempt.recognizedLanguageCode
        }
        try jobStore.beginReprocessingAttempt(checkpointedAttempt, updatedAt: startedAt)

        do {
            try Task.checkCancellation()
            let coreSource: DictationReprocessingAttemptSource
            switch source {
            case .savedASRCheckpoint(let savedTranscript):
                coreSource = .savedASRCheckpoint(
                    text: savedTranscript,
                    recognizedLanguageCode: sourceAttempt.recognizedLanguageCode)
            case .confirmedAudio:
                createdTemporaryWAV = true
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
                coreSource = .confirmedAudio(
                    url: temporaryWAVURL,
                    fallbackLanguageCode: sourceAttempt.configuration.languageCode)
            case .activeResult(let activeResultTranscript):
                coreSource = .activeResult(
                    text: activeResultTranscript,
                    languageCode: sourceAttempt.configuration.languageCode)
            }
            audioJournalReadLease?.release()
            let runner = DictationReprocessingAttemptRunner(
                audioTranscriber: AppShellReprocessingAudioAdapter(
                    transcriber: audioTranscriber,
                    configuration: sourceAttempt.configuration),
                checkpointStore: AppShellReprocessingCheckpointAdapter(
                    jobStore: jobStore,
                    attemptID: attempt.id),
                textStage: AppShellReprocessingTextAdapter(
                    textStage: textStage,
                    configuration: sourceAttempt.configuration))
            let processed = try await runner.run(source: coreSource)
            let transcript = processed.transcript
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
                    languageCode: processed.languageCode ?? sourceAttempt.configuration.languageCode,
                    mode: sourceAttempt.pipeline == .live ? .streaming : .finalize,
                    deliveryOutcome: .historyOnlyNoTarget,
                    jobID: jobID))
            publishProcessingOutcome(
                processed.aiUnavailableReason.map {
                    .failedFallback(
                        text: processed.transcript,
                        modelID: sourceAttempt.configuration.aiModelID,
                        reason: $0)
                } ?? processed.outcome)
        } catch {
            let wasCancelled = error is CancellationError || Task.isCancelled
            do {
                try jobStore.recordReprocessingFailure(
                    job: job,
                    attemptID: attempt.id,
                    wasCancelled: wasCancelled,
                    failureMessage: error.localizedDescription,
                    updatedAt: Date())
            } catch JobPersistenceError.jobIsDeleting {
                throw CancellationError()
            }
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

private struct AppShellReprocessingAudioAdapter: DictationOrchestrationCore.DictationReprocessingAudioTranscribing {
    let transcriber: any DictationReprocessingAudioTranscribing
    let configuration: DictationConfigurationSnapshot

    func transcribe(audioURL: URL) async throws -> FinalTranscript {
        try await transcriber.transcribe(configuration: configuration, audioURL: audioURL)
    }
}

private struct AppShellReprocessingCheckpointAdapter: DictationReprocessingASRCheckpointSaving {
    let jobStore: any DictationReprocessingJobStoring
    let attemptID: UUID

    func saveASRCheckpoint(
        transcript: String,
        recognizedLanguageCode: String?
    ) async throws {
        try jobStore.saveReprocessingASRCheckpoint(
            attemptID: attemptID,
            transcript: transcript,
            recognizedLanguageCode: recognizedLanguageCode,
            updatedAt: Date())
    }
}

private struct AppShellReprocessingTextAdapter: DictationReprocessingTextProcessing {
    let textStage: DictationReprocessingTextStage
    let configuration: DictationConfigurationSnapshot

    func process(text: String) async throws -> DictationReprocessingTextResult {
        try await textStage.process(text: text, configuration: configuration)
    }
}
