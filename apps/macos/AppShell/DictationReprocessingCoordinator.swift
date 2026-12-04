import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import JobPersistence
import SnippetCore

final class DictationReprocessingCoordinator: @unchecked Sendable {
    typealias Operation = @Sendable (UUID) async throws -> Void
    typealias AIServiceProvider = @Sendable () throws -> AIProcessingService
    typealias FinalTranscriptPublisher = @Sendable (FinalTranscriptEvent) -> Void
    typealias DiagnosticPublisher = @Sendable (String) -> Void
    typealias ProcessingOutcomePublisher = @Sendable (AIProcessingOutcome) -> Void
    typealias AudioTranscriptionOperation = @Sendable (
        DictationConfigurationSnapshot, URL
    ) async throws -> FinalTranscript

    private let lock = NSLock()
    private let jobStore: any DictationReprocessingJobStoring
    private let audioArtifacts: any AudioJournalArtifactAccessing
    private let speechModelArtifactLocator: SpeechModelArtifactLocator
    private let textProcessor: DictationTextProcessor
    private let finalTextProcessing: any FinalTextProcessing
    private let aiServiceProvider: AIServiceProvider
    private let publishFinalTranscript: FinalTranscriptPublisher
    private let publishDiagnostic: DiagnosticPublisher
    private let publishProcessingOutcome: ProcessingOutcomePublisher
    private let injectedOperation: Operation?
    private let audioTranscriptionOperation: AudioTranscriptionOperation?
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
        self.speechModelArtifactLocator = speechModelArtifactLocator
        self.textProcessor = textProcessor
        self.finalTextProcessing = finalTextProcessing
        self.aiServiceProvider = aiServiceProvider
        self.publishFinalTranscript = publishFinalTranscript
        self.publishDiagnostic = publishDiagnostic
        self.publishProcessingOutcome = publishProcessingOutcome
        self.injectedOperation = injectedOperation
        self.audioTranscriptionOperation = audioTranscriptionOperation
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
        let canReprocessAudio = hasConfirmedAudio
            && sourceAttempt.configuration.hasCompleteReprocessingOptions
        let canReprocessText = sourceAttempt.configuration.pipelineVersion > 0
            && activeTranscript != nil
        guard canReprocessAudio || canResumeTextProcessing || canReprocessText else {
            if hasConfirmedAudio {
                throw JobPersistenceError.invalidData(
                    "Audio kann für dieses ältere Diktat nicht erneut transkribiert werden, weil die ursprünglichen Audio- und ASR-Einstellungen fehlen.")
            }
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
            checkpointStage: canResumeTextProcessing
                ? DictationProcessingCheckpointStage.asrComplete.rawValue
                : (canReprocessAudio
                    ? DictationProcessingCheckpointStage.asr.rawValue
                    : DictationProcessingCheckpointStage.text.rawValue),
            checkpointOffset: sourceAttempt.checkpointOffset,
            failureMessage: nil)
        try jobStore.beginReprocessingAttempt(attempt, updatedAt: startedAt)

        do {
            try Task.checkCancellation()
            if canResumeTextProcessing, let savedASRTranscript {
                try jobStore.saveReprocessingASRCheckpoint(
                    attemptID: attempt.id,
                    transcript: savedASRTranscript,
                    recognizedLanguageCode: sourceAttempt.recognizedLanguageCode,
                    updatedAt: Date())
            }
            let recognition: FinalTranscript?
            var transcript: String
            let resultLanguageCode: String
            if canResumeTextProcessing, let savedASRTranscript {
                recognition = nil
                transcript = textProcessor.normalize(savedASRTranscript)
                resultLanguageCode = sourceAttempt.recognizedLanguageCode ?? sourceAttempt.configuration.languageCode
            } else if canReprocessAudio {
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
                let final: FinalTranscript
                if let audioTranscriptionOperation {
                    final = try await audioTranscriptionOperation(
                        sourceAttempt.configuration,
                        temporaryWAVURL)
                } else {
                    let (engine, modelURL, config) = try reprocessingEngine(for: sourceAttempt.configuration)
                    defer { engine.releaseResources() }
                    try await engine.prepare(modelAt: modelURL, config: config)
                    try Task.checkCancellation()
                    final = try await engine.transcribeFile(
                        url: temporaryWAVURL,
                        configuration: config)
                }
                try jobStore.saveReprocessingASRCheckpoint(
                    attemptID: attempt.id,
                    transcript: final.text,
                    recognizedLanguageCode: final.language ?? sourceAttempt.configuration.languageCode,
                    updatedAt: Date())
                recognition = final
                transcript = textProcessor.normalize(final.text)
                resultLanguageCode = final.language ?? sourceAttempt.configuration.languageCode
            } else {
                recognition = nil
                transcript = textProcessor.normalize(activeTranscript?.transcript ?? "")
                resultLanguageCode = sourceAttempt.configuration.languageCode
            }
            audioJournalReadLease?.release()
            try Task.checkCancellation()
            let snapshot = sourceAttempt.configuration
            let locale = reprocessingLocale(snapshot.languageCode)
            let snippetMatcher = DefaultSnippetMatcher(
                rules: snapshot.snippetRules.map {
                    SnippetRule(
                        id: $0.id,
                        trigger: $0.trigger,
                        replacement: $0.replacement,
                        caseSensitive: $0.caseSensitive,
                        localeIdentifier: $0.localeIdentifier)
                })
            let aiSettings = try reprocessingAIConfiguration(snapshot)
            let aiService = try aiServiceProvider()
            let aiUnavailableReason = reprocessingAIUnavailableReason(
                snapshot: snapshot,
                configuration: aiSettings,
                service: aiService)
            let processed = await finalTextProcessing.process(
                text: transcript,
                input: FinalTextPipelineInput(
                    locale: locale,
                    snippetMatcher: snippetMatcher,
                    aiService: aiUnavailableReason == nil
                        ? aiService
                        : AIProcessingService(providers: []),
                    configuration: aiSettings,
                    context: nil,
                    dictionaryTerms: snapshot.dictionaryTerms,
                    aiDisabledReason: "Final AI processing is disabled in the saved attempt settings."))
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
                aiUnavailableReason.map {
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

    private func reprocessingEngine(
        for snapshot: DictationConfigurationSnapshot
    ) throws -> (any SpeechRecognitionEngine, URL, ASRConfig) {
        guard let descriptor = LocalVoiceModelCatalog.model(id: snapshot.modelID, includeParakeet: true),
              descriptor.providerID == snapshot.modelProviderID,
              let modelFileName = descriptor.localFileName else {
            throw JobPersistenceError.invalidData(
                "Das gespeicherte Sprachmodell \(snapshot.modelID) ist nicht mehr im Modellkatalog verfügbar.")
        }
        let modelURL = try speechModelArtifactLocator.resolve(
            for: descriptor,
            modelFileName: modelFileName)
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw ASREngineError.modelNotLoaded
        }
        let config = try SnapshotASRConfigurationResolver().resolve(
            snapshot: snapshot,
            modelDescriptor: descriptor)
        return (try SpeechRecognitionEngineFactory.make(for: descriptor), modelURL, config)
    }

    private func reprocessingAIConfiguration(
        _ snapshot: DictationConfigurationSnapshot
    ) throws -> AIProcessingConfiguration {
        guard let revisionGoal = AIRevisionGoal(rawValue: snapshot.aiOptions.revisionGoal),
              let formattingMode = AIFormattingMode(rawValue: snapshot.aiOptions.formattingMode),
              let style = AIWritingStyle(rawValue: snapshot.aiOptions.writingStyle),
              let salutation = AISalutation(rawValue: snapshot.aiOptions.salutation) else {
            throw JobPersistenceError.invalidData("Der gespeicherte AI-Konfigurationssnapshot ist ungültig.")
        }
        return AIProcessingConfiguration(
            enabled: snapshot.aiOptions.enabled,
            selectedModelID: snapshot.aiModelID,
            applyDuringLiveInsertion: snapshot.aiOptions.applyDuringLiveInsertion,
            applyToFinalResult: snapshot.aiOptions.applyToFinalResult,
            revisionGoal: revisionGoal,
            formattingMode: formattingMode,
            style: style,
            salutation: salutation,
            cleanupEnabled: snapshot.aiOptions.cleanupEnabled,
            cleanupIntensity: snapshot.aiOptions.cleanupIntensity,
            toneAdjustmentEnabled: snapshot.aiOptions.toneAdjustmentEnabled,
            salutationAdjustmentEnabled: snapshot.aiOptions.salutationAdjustmentEnabled,
            formatAdaptationEnabled: snapshot.aiOptions.formatAdaptationEnabled)
    }

    private func reprocessingAIUnavailableReason(
        snapshot: DictationConfigurationSnapshot,
        configuration: AIProcessingConfiguration,
        service: AIProcessingService
    ) -> String? {
        guard configuration.enabled,
              configuration.applyToFinalResult,
              configuration.requiresAIModelInvocation else { return nil }
        guard let modelID = snapshot.aiModelID else {
            return "The saved AI selection is unavailable because this attempt has no selected model. Keeping the original text."
        }
        guard let providerID = snapshot.aiProviderID else {
            return "The saved AI selection is unavailable because this attempt has no provider identity. Keeping the original text."
        }
        guard let model = service.catalog().model(id: modelID) else {
            return "The saved AI model \(modelID) is not available in the configured provider catalog. Keeping the original text."
        }
        guard model.providerID == providerID else {
            return "The saved AI model \(modelID) belongs to provider \(model.providerID), but this attempt selected provider \(providerID). Keeping the original text."
        }
        guard model.availability.isAvailable else {
            let reason = model.availability.reason ?? "The saved AI model is currently unavailable."
            return "The saved AI model \(modelID) is unavailable: \(reason) Keeping the original text."
        }
        return nil
    }

    private func reprocessingLocale(_ languageCode: String) -> Locale {
        switch languageCode {
        case "de": return Locale(identifier: "de_DE")
        case "en": return Locale(identifier: "en_US")
        default: return Locale(identifier: languageCode)
        }
    }
}

struct SnapshotASRConfigurationResolver {
    func resolve(
        snapshot: DictationConfigurationSnapshot,
        modelDescriptor: VoiceModelDescriptor
    ) throws -> ASRConfig {
        guard (1...4).contains(snapshot.snapshotSchemaVersion) else {
            throw JobPersistenceError.invalidData(
                "Der gespeicherte Konfigurationssnapshot verwendet eine nicht unterstützte Version (\(snapshot.snapshotSchemaVersion)).")
        }
        guard let latency = LatencyProfile(rawValue: snapshot.asrOptions.effectiveLatencyProfile) else {
            throw JobPersistenceError.invalidData("Das gespeicherte Latenzprofil ist ungültig.")
        }
        let whisperOptions: SnapshotWhisperDecodingOptions?
        if modelDescriptor.runtime == .whisperCpp {
            if snapshot.snapshotSchemaVersion >= 4 {
                guard let persistedOptions = snapshot.asrOptions.whisperDecodingOptions else {
                    throw JobPersistenceError.invalidData(
                        "Der gespeicherte Whisper-Konfigurationssnapshot enthält keine Decoderoptionen.")
                }
                whisperOptions = persistedOptions
            } else {
                whisperOptions = nil
            }
        } else {
            whisperOptions = nil
        }
        let isLegacySnapshot = snapshot.snapshotSchemaVersion < 4
        let threadCount = whisperOptions?.threadCount
            ?? (isLegacySnapshot && modelDescriptor.runtime == .whisperCpp
                ? snapshot.asrOptions.effectiveThreadCount
                : 0)
        let beamSize = whisperOptions?.beamSize
            ?? (isLegacySnapshot && modelDescriptor.runtime == .whisperCpp
                ? snapshot.asrOptions.effectiveBeamSize
                : 0)
        let chunkMilliseconds = whisperOptions?.chunkMilliseconds
            ?? (isLegacySnapshot && modelDescriptor.runtime == .whisperCpp
                ? snapshot.asrOptions.effectiveChunkMilliseconds
                : 0)
        return ASRConfig(
            languageHint: snapshot.languageCode == "auto" ? nil : snapshot.languageCode,
            initialPrompt: snapshot.asrPrompt,
            translationMode: snapshot.translationEnabled ? .toEnglish : .original,
            modelID: modelDescriptor.id,
            maximumRecordingDurationSeconds: snapshot.asrOptions.maximumRecordingDurationSeconds,
            latencyProfile: latency,
            threadCount: threadCount,
            beamSize: beamSize,
            chunkMilliseconds: chunkMilliseconds)
    }
}
