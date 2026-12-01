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
    private let durableJobCoordinator: DurableDictationJobCoordinator
    private let speechModelArtifactLocator: SpeechModelArtifactLocator
    private let textProcessor: DictationTextProcessor
    private let aiServiceProvider: AIServiceProvider
    private let publishFinalTranscript: FinalTranscriptPublisher
    private let publishDiagnostic: DiagnosticPublisher
    private let publishProcessingOutcome: ProcessingOutcomePublisher
    private let injectedOperation: Operation?
    private let audioTranscriptionOperation: AudioTranscriptionOperation?
    private var activeJobIDValue: UUID?
    private var activeTaskValue: Task<Void, Error>?

    init(
        durableJobCoordinator: DurableDictationJobCoordinator,
        speechModelArtifactLocator: SpeechModelArtifactLocator,
        textProcessor: DictationTextProcessor,
        aiServiceProvider: @escaping AIServiceProvider,
        publishFinalTranscript: @escaping FinalTranscriptPublisher,
        publishDiagnostic: @escaping DiagnosticPublisher,
        publishProcessingOutcome: @escaping ProcessingOutcomePublisher,
        injectedOperation: Operation?,
        audioTranscriptionOperation: AudioTranscriptionOperation?
    ) {
        self.durableJobCoordinator = durableJobCoordinator
        self.speechModelArtifactLocator = speechModelArtifactLocator
        self.textProcessor = textProcessor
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
        let repository = try durableJobCoordinator.openRepository()
        let job = try repository.job(id: jobID)
        guard job.state != .deleting else {
            throw JobPersistenceError.invalidData(
                "Dieses Diktat wird gelöscht und kann nicht mehr verarbeitet werden.")
        }
        let sourceAttempts = try repository.listAttempts(jobID: jobID)
        guard let sourceAttempt = sourceAttempts.max(by: { $0.updatedAt < $1.updatedAt }) else {
            throw JobPersistenceError.invalidData("Für dieses Diktat gibt es keinen Verarbeitungssnapshot.")
        }
        let audioURL = durableJobCoordinator.audioJournalURL(jobID: jobID)
        let temporaryWAVURL = durableJobCoordinator.audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString)-\(UUID().uuidString).wav", isDirectory: false)
        defer {
            if FileManager.default.fileExists(atPath: temporaryWAVURL.path) {
                do {
                    try FileManager.default.removeItem(at: temporaryWAVURL)
                } catch {
                    publishDiagnostic(
                        "Temporäre Reprocessing-Datei konnte nicht entfernt werden: \(error.localizedDescription)")
                }
            }
        }

        let activeTranscript = try repository.resultRevisions(jobID: jobID).first(where: \.isActive)
        let savedASRTranscript = sourceAttempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
            ? sourceAttempt.asrTranscript
            : nil
        let canResumeTextProcessing = savedASRTranscript?.isEmpty == false
        let audioJournalReadLease = canResumeTextProcessing
            ? nil
            : durableJobCoordinator.acquireAudioJournalReadLease(jobID: jobID)
        defer { audioJournalReadLease?.release() }
        try Task.checkCancellation()
        let expectedByteCount = sourceAttempt.checkpointOffset.multipliedReportingOverflow(by: 4)
        let hasConfirmedAudio: Bool
        if audioJournalReadLease != nil,
           !expectedByteCount.overflow, sourceAttempt.checkpointOffset > 0,
           let audioAttributes = try? FileManager.default.attributesOfItem(atPath: audioURL.path),
           let audioFileSize = audioAttributes[.size] as? NSNumber {
            hasConfirmedAudio = audioFileSize.int64Value >= expectedByteCount.partialValue
        } else {
            hasConfirmedAudio = false
        }
        if !hasConfirmedAudio { audioJournalReadLease?.release() }
        let canReprocessText = sourceAttempt.configuration.pipelineVersion > 0
            && activeTranscript != nil
        guard hasConfirmedAudio || canResumeTextProcessing || canReprocessText else {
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
                : (hasConfirmedAudio
                    ? DictationProcessingCheckpointStage.asr.rawValue
                    : DictationProcessingCheckpointStage.text.rawValue),
            checkpointOffset: sourceAttempt.checkpointOffset,
            failureMessage: nil)
        try repository.beginAttempt(attempt, updatedAt: startedAt)

        do {
            try Task.checkCancellation()
            if canResumeTextProcessing, let savedASRTranscript {
                try repository.saveASRCheckpoint(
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
            } else if hasConfirmedAudio {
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
                try repository.saveASRCheckpoint(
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
            let processed = await FinalTextPipeline().process(
                text: transcript,
                locale: locale,
                snippetMatcher: snippetMatcher,
                aiService: try aiServiceProvider(),
                configuration: aiSettings,
                context: snapshot.finalPromptContext,
                dictionaryTerms: snapshot.dictionaryTerms,
                aiDisabledReason: "Final AI processing is disabled in the saved attempt settings.")
            try Task.checkCancellation()
            transcript = processed.transcript
            guard !transcript.isEmpty else {
                throw JobPersistenceError.invalidData("Die Wiederverarbeitung ergab keinen Transkripttext.")
            }

            _ = try repository.appendResultRevision(
                jobID: jobID,
                attemptID: attempt.id,
                transcript: transcript,
                createdAt: Date())
            durableJobCoordinator.applyAudioRetention(jobID: jobID) { [publishDiagnostic] error in
                publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
            }
            publishFinalTranscript(
                FinalTranscriptEvent(
                    text: transcript,
                    languageCode: recognition?.language ?? resultLanguageCode,
                    mode: sourceAttempt.pipeline == .live ? .streaming : .finalize,
                    deliveryOutcome: .historyOnlyNoTarget,
                    jobID: jobID))
            publishProcessingOutcome(processed.outcome)
        } catch {
            let wasCancelled = error is CancellationError || Task.isCancelled
            let jobState: DictationJobState = job.activeResultRevisionID == nil
                ? (wasCancelled ? .interrupted : .failed) : job.state
            try repository.transitionJobAndAttempt(
                jobID: jobID, attemptID: attempt.id, jobState: jobState,
                attemptState: wasCancelled ? .interrupted : .failed,
                checkpointStage: nil,
                failureMessage: wasCancelled ? nil : error.localizedDescription,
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
        guard let latency = LatencyProfile(rawValue: snapshot.asrOptions.effectiveLatencyProfile) else {
            throw JobPersistenceError.invalidData("Das gespeicherte Latenzprofil ist ungültig.")
        }
        let config = ASRConfig(
            languageHint: snapshot.languageCode == "auto" ? nil : snapshot.languageCode,
            initialPrompt: snapshot.asrPrompt,
            translationMode: snapshot.translationEnabled ? .toEnglish : .original,
            modelID: descriptor.id,
            maximumRecordingDurationSeconds: snapshot.asrOptions.maximumRecordingDurationSeconds,
            latencyProfile: latency,
            threadCount: snapshot.asrOptions.effectiveThreadCount,
            beamSize: snapshot.asrOptions.effectiveBeamSize,
            chunkMilliseconds: snapshot.asrOptions.effectiveChunkMilliseconds)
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

    private func reprocessingLocale(_ languageCode: String) -> Locale {
        switch languageCode {
        case "de": return Locale(identifier: "de_DE")
        case "en": return Locale(identifier: "en_US")
        default: return Locale(identifier: languageCode)
        }
    }
}
