import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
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
    private let modelLocator: SpeechModelArtifactLocator
    private let aiServiceProvider: AIServiceProvider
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
        self.modelLocator = speechModelArtifactLocator
        self.aiServiceProvider = aiServiceProvider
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
        start(ReprocessingRequest(jobID: jobID, intent: .resume))
    }

    func start(_ request: ReprocessingRequest) -> Task<Void, Error>? {
        let jobID = request.jobID
        return withLock {
            guard activeTaskValue == nil else { return nil }
            activeJobIDValue = jobID
            let task = Task { [self] in
                defer { finish(jobID: jobID) }
                if let injectedOperation {
                    try await injectedOperation(jobID)
                    try Task.checkCancellation()
                    return
                }
                try await performReprocessing(request)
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

    private func performReprocessing(_ request: ReprocessingRequest) async throws {
        let jobID = request.jobID
        try Task.checkCancellation()
        let snapshot = try jobStore.loadReprocessingSnapshot(jobID: jobID)
        let job = snapshot.job
        let sourceAttempt = snapshot.sourceAttempt
        let audioURL = audioArtifacts.audioJournalURL(jobID: jobID)
        let temporaryWAVURL = audioArtifacts.temporaryFinalizationWAVURL(jobID: jobID)
        var createdTemporaryWAV = false
        defer {
            if createdTemporaryWAV {
                do {
                    try audioArtifacts.removeTemporaryFinalizationWAV(at: temporaryWAVURL)
                } catch {
                    publishDiagnostic(
                        "Temporäre Reprocessing-Datei konnte nicht entfernt werden: \(error.localizedDescription)")
                }
            }
        }

        let activeTranscript = snapshot.activeResult
        let configuration: DictationConfigurationSnapshot
        let savedASRTranscript: String?
        let activeText: String?
        let needsAudio: Bool
        switch request.intent {
        case .resume:
            configuration = sourceAttempt.configuration
            if sourceAttempt.sourceResultRevisionID != nil {
                guard snapshot.boundResult != nil else {
                    throw JobPersistenceError.invalidData("Die gebundene Quellrevision wurde gelöscht.")
                }
                savedASRTranscript = nil
                activeText = snapshot.boundResult?.transcript
                needsAudio = false
                break
            }
            savedASRTranscript = sourceAttempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
                ? sourceAttempt.asrTranscript : nil
            activeText = activeTranscript?.transcript
            needsAudio = savedASRTranscript?.isEmpty != false
        case .retranscribe(let options):
            configuration = try audioSnapshot(options)
            savedASRTranscript = nil
            activeText = nil
            needsAudio = true
        case .processText(let options):
            guard activeTranscript != nil, let activeAttempt = snapshot.activeAttempt else {
                throw JobPersistenceError.invalidData("Für die aktive Ergebnisversion fehlt der ursprüngliche Verarbeitungsversuch.")
            }
            configuration = try textSnapshot(options, original: activeAttempt.configuration)
            savedASRTranscript = nil
            activeText = activeTranscript?.transcript
            needsAudio = false
        }
        let audioJournalReadLease = needsAudio
            ? try audioArtifacts.acquireAudioJournalReadLease(jobID: jobID) : nil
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
            let usesTextSource: Bool
            switch request.intent {
            case .processText: usesTextSource = true
            case .resume: usesTextSource = sourceAttempt.sourceResultRevisionID != nil
            case .retranscribe: usesTextSource = false
            }
            if usesTextSource, let activeText {
                source = .activeResult(transcript: activeText)
            } else {
                source = try DictationReprocessingSourcePolicy().select(
                savedASRTranscript: savedASRTranscript,
                hasConfirmedAudio: hasConfirmedAudio,
                hasCompatibleASRConfiguration: configuration.hasCompleteReprocessingOptions,
                activeResultTranscript: activeText,
                    pipelineVersion: configuration.pipelineVersion)
            }
        } catch DictationReprocessingSourceSelectionError.confirmedAudioHasNoCompatibleASRConfiguration {
            throw JobPersistenceError.invalidData(
                "Audio kann für dieses ältere Diktat nicht erneut transkribiert werden, weil die ursprünglichen Audio- und ASR-Einstellungen fehlen.")
        } catch DictationReprocessingSourceSelectionError.noRecoverableSource {
            throw JobPersistenceError.invalidData(
                "Für dieses Diktat sind weder bestätigtes Audio noch ein gespeichertes Transkript verfügbar.")
        }

        let startedAt = Date()
        var attempt = DictationProcessingAttempt(
            id: UUID(),
            jobID: jobID,
            pipeline: .reprocess,
            state: .running,
            configuration: configuration,
            createdAt: startedAt,
            updatedAt: startedAt,
            checkpointStage: reprocessingCheckpointStage(for: source),
            checkpointOffset: sourceAttempt.checkpointOffset,
            failureMessage: nil)
        if case .savedASRCheckpoint(let transcript) = source {
            attempt.asrTranscript = transcript
            attempt.recognizedLanguageCode = sourceAttempt.recognizedLanguageCode
        }
        if case .activeResult = source {
            if case .processText = request.intent {
                attempt.sourceResultRevisionID = activeTranscript?.id
            } else {
                attempt.sourceResultRevisionID = sourceAttempt.sourceResultRevisionID ?? activeTranscript?.id
            }
        }
        try jobStore.beginReprocessingAttempt(attempt, updatedAt: startedAt)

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
                        inputLevelCompensationEnabled: configuration.audioProcessing.inputLevelCompensationEnabled,
                        silenceRemovalEnabled: configuration.audioProcessing.silenceRemovalEnabled,
                        dynamicNormalizationEnabled: configuration.audioProcessing.dynamicNormalizationEnabled,
                        noiseSuppressionLevel: configuration.audioProcessing.noiseSuppressionLevel),
                    encoding: .float32)
                audioJournalReadLease?.release()
                try Task.checkCancellation()
                coreSource = .confirmedAudio(
                    url: temporaryWAVURL,
                    fallbackLanguageCode: configuration.languageCode)
            case .activeResult(let activeResultTranscript):
                coreSource = .activeResult(
                    text: activeResultTranscript,
                    languageCode: configuration.languageCode)
            }
            audioJournalReadLease?.release()
            let runner = DictationReprocessingAttemptRunner(
                audioTranscriber: AppShellReprocessingAudioAdapter(
                    transcriber: audioTranscriber,
                    configuration: configuration),
                checkpointStore: AppShellReprocessingCheckpointAdapter(
                    jobStore: jobStore,
                    attemptID: attempt.id),
                textStage: AppShellReprocessingTextAdapter(
                    textStage: textStage,
                    configuration: configuration))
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
            if activeTranscript == nil {
                publishFinalTranscript(
                    FinalTranscriptEvent(
                        text: transcript,
                        languageCode: processed.languageCode ?? configuration.languageCode,
                        mode: sourceAttempt.pipeline == .live ? .streaming : .finalize,
                        deliveryOutcome: .historyOnlyNoTarget,
                        jobID: jobID))
            } else {
                publishDiagnostic("Neue Version im Verlauf gespeichert. Die aktive Version bleibt unverändert.")
            }
            publishProcessingOutcome(
                processed.aiUnavailableReason.map {
                    .failedFallback(
                        text: processed.transcript,
                        modelID: configuration.aiModelID,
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

    private func audioSnapshot(_ options: DictationStartOptions) throws -> DictationConfigurationSnapshot {
        guard let descriptor = LocalVoiceModelCatalog.model(id: options.selectedVoiceModelID, includeParakeet: true),
              let fileName = descriptor.localFileName else { throw ASREngineError.modelNotLoaded }
        let modelURL = try modelLocator.resolveInstalledArtifact(for: descriptor)
        guard FileManager.default.fileExists(atPath: modelURL.path) else { throw ASREngineError.modelNotLoaded }
        let resolved = SpeechRuntimeConfigurationResolver(capabilityProfiler: CapabilityProfiler()).configure(
            selection: SpeechRuntimeModelSelection(modelDescriptor: descriptor, modelFileName: fileName),
            options: options, runtimeMode: .finalize,
            policy: descriptor.runtime == .whisperCpp ? .whisperCLI : .managed)
        return try DictationConfigurationSnapshotFactory().make(from: DictationConfigurationSnapshotInput(
            selectedVoiceProviderID: options.selectedVoiceProviderID, selectedVoiceModelID: options.selectedVoiceModelID,
            voiceModel: descriptor, modelRevision: modelLocator.installedRevision(for: descriptor),
            languageCode: options.language.rawValue, asrConfig: resolved.asrConfiguration,
            audioProcessing: options.audioProcessing, snippetRules: options.snippetRules,
            dictionaryTerms: options.dictionaryTerms, aiProcessing: options.aiProcessing,
            aiModel: aiServiceProvider().catalog().model(id: options.aiProcessing.selectedModelID),
            asrPrompt: options.asrInitialPrompt))
    }

    /// The text-only action never resolves an audio artifact or changes the original ASR provenance.
    private func textSnapshot(
        _ options: DictationStartOptions, original: DictationConfigurationSnapshot
    ) throws -> DictationConfigurationSnapshot {
        let factory = DictationConfigurationSnapshotFactory()
        let aiModel = try aiServiceProvider().catalog().model(id: options.aiProcessing.selectedModelID)
        return DictationConfigurationSnapshot(
            snapshotSchemaVersion: original.snapshotSchemaVersion, pipelineVersion: 1,
            modelProviderID: original.modelProviderID, modelID: original.modelID,
            modelRevision: original.modelRevision, languageCode: original.languageCode,
            translationEnabled: original.translationEnabled, preprocessingVersion: original.preprocessingVersion,
            audioProcessing: original.audioProcessing, asrOptions: original.asrOptions,
            aiProviderID: aiModel?.providerID, aiModelID: aiModel?.id,
            snippetRules: factory.snippets(options.snippetRules), dictionaryTerms: options.dictionaryTerms,
            aiOptions: factory.aiSettings(options.aiProcessing), asrPrompt: original.asrPrompt)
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
