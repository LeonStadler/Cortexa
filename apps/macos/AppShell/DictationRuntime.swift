import AIProcessingCore
import ASRCore
import AVFoundation
import AppKit
import ApplicationServices
import AudioCore
import CapabilityCore
import Carbon
import Foundation
import FluidASRMac
import JobPersistence
import SessionCore
import SnippetCore
import TextTargetMac

enum DictationMode {
    case finalize
    case streaming
}

enum DictationLanguage: String, CaseIterable, Identifiable {
    case german = "de"
    case english = "en"
    case french = "fr"
    case spanish = "es"
    case italian = "it"
    case dutch = "nl"
    case portuguese = "pt"
    case polish = "pl"
    case turkish = "tr"
    case czech = "cs"
    case chinese = "zh"
    case auto = "auto"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .german:
            return "Deutsch"
        case .english:
            return "Englisch"
        case .french:
            return "Französisch"
        case .spanish:
            return "Spanisch"
        case .italian:
            return "Italienisch"
        case .dutch:
            return "Niederländisch"
        case .portuguese:
            return "Portugiesisch"
        case .polish:
            return "Polnisch"
        case .turkish:
            return "Türkisch"
        case .czech:
            return "Tschechisch"
        case .chinese:
            return "Chinesisch"
        case .auto:
            return "Auto"
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .german):
            return "German"
        case ("en", .english):
            return "English"
        case ("en", .french):
            return "French"
        case ("en", .spanish):
            return "Spanish"
        case ("en", .italian):
            return "Italian"
        case ("en", .dutch):
            return "Dutch"
        case ("en", .portuguese):
            return "Portuguese"
        case ("en", .polish):
            return "Polish"
        case ("en", .turkish):
            return "Turkish"
        case ("en", .czech):
            return "Czech"
        case ("en", .chinese):
            return "Chinese"
        case ("en", .auto):
            return "Auto"
        default:
            return displayName
        }
    }

    var asrHint: String? {
        switch self {
        case .german:
            return "de"
        case .english:
            return "en"
        case .french:
            return "fr"
        case .spanish:
            return "es"
        case .italian:
            return "it"
        case .dutch:
            return "nl"
        case .portuguese:
            return "pt"
        case .polish:
            return "pl"
        case .turkish:
            return "tr"
        case .czech:
            return "cs"
        case .chinese:
            return "zh"
        case .auto:
            return "auto"
        }
    }

    var locale: Locale {
        switch self {
        case .german:
            return Locale(identifier: "de_DE")
        case .english:
            return Locale(identifier: "en_US")
        case .french:
            return Locale(identifier: "fr_FR")
        case .spanish:
            return Locale(identifier: "es_ES")
        case .italian:
            return Locale(identifier: "it_IT")
        case .dutch:
            return Locale(identifier: "nl_NL")
        case .portuguese:
            return Locale(identifier: "pt_PT")
        case .polish:
            return Locale(identifier: "pl_PL")
        case .turkish:
            return Locale(identifier: "tr_TR")
        case .czech:
            return Locale(identifier: "cs_CZ")
        case .chinese:
            return Locale(identifier: "zh_CN")
        case .auto:
            return Locale.current
        }
    }
}

enum TranslationOutputMode: String, CaseIterable, Identifiable {
    case original
    case english

    var id: String { rawValue }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .original):
            return "Original"
        case ("en", .english):
            return "English"
        case (_, .original):
            return "Keine Übersetzung"
        case (_, .english):
            return "Nach Englisch"
        }
    }

    var asrTranslationMode: ASRTranslationMode {
        switch self {
        case .original:
            return .original
        case .english:
            return .toEnglish
        }
    }
}

enum DictationPerformance: String, CaseIterable, Identifiable {
    case auto
    case fast
    case balanced
    case accurate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:
            return "Auto"
        case .fast:
            return "Schnell"
        case .balanced:
            return "Ausgeglichen"
        case .accurate:
            return "Präzise"
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .auto):
            return "Auto"
        case ("en", .fast):
            return "Fast"
        case ("en", .balanced):
            return "Balanced"
        case ("en", .accurate):
            return "Accurate"
        default:
            return displayName
        }
    }
}

struct DictationStartOptions {
    let mode: DictationMode
    let language: DictationLanguage
    let translationOutput: TranslationOutputMode
    let performance: DictationPerformance
    let selectedVoiceProviderID: String
    let selectedVoiceModelID: String
    let liveRewriteScope: LiveRewriteScope
    let snippetRules: [SnippetRule]
    let finalResultDeliveryMode: FinalResultDeliveryMode
    let clipboardFallbackWhenNoTarget: Bool
    let simulateKeypresses: Bool
    let restoreClipboardAfterPaste: Bool
    let autoSendAfterPaste: Bool
    let muteMusicWhileDictating: Bool
    let asrInitialPrompt: String?
    let dictionaryTerms: [String]
    let liveContextText: String?
    let finalContextText: String?
    let aiProcessing: AIProcessingConfiguration
    let audioProcessing: AudioProcessingConfiguration
    let soundFeedback: SoundFeedbackConfiguration
}

enum FinalResultDeliveryMode: String, CaseIterable, Identifiable {
    case insert
    case clipboardOnly

    var id: String { rawValue }
}

enum FinalTranscriptDeliveryOutcome: Equatable {
    case inserted
    case copiedToClipboard
    case historyOnlyNoTarget
    case failed(String)
}

struct FinalTranscriptEvent {
    let text: String
    let languageCode: String
    let mode: DictationMode
    let deliveryOutcome: FinalTranscriptDeliveryOutcome
    let jobID: UUID?

    init(
        text: String,
        languageCode: String,
        mode: DictationMode,
        deliveryOutcome: FinalTranscriptDeliveryOutcome,
        jobID: UUID? = nil
    ) {
        self.text = text
        self.languageCode = languageCode
        self.mode = mode
        self.deliveryOutcome = deliveryOutcome
        self.jobID = jobID
    }
}

struct RecoverableDictationSummary: Identifiable, Equatable {
    let id: UUID
    let createdAt: Date
    let state: DictationJobState
    let modelID: String
    let languageCode: String
    let confirmedSampleCount: Int64
    let hasConfirmedAudio: Bool
    let canReprocessText: Bool
    let failureMessage: String?
}

enum DictationRuntimeError: LocalizedError {
    case alreadyRunning
    case notRunning
    case microphonePermissionDenied
    case accessibilityPermissionDenied
    case focusedElementUnavailable
    case unsupportedTextTarget
    case invalidAudioPipeline
    case audioConversionFailed(String)
    case audioBufferUnavailable
    case unsafePasteFallback
    case audioRetentionCleanupFailed([String])
    case pendingDeletionCleanupFailed([String])

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "Diktat läuft bereits."
        case .notRunning:
            return "Kein aktives Diktat."
        case .microphonePermissionDenied:
            return "Mikrofonberechtigung fehlt."
        case .accessibilityPermissionDenied:
            return "Bedienungshilfen-Berechtigung fehlt."
        case .focusedElementUnavailable:
            return "Kein fokussiertes Textfeld gefunden."
        case .unsupportedTextTarget:
            return "Das fokussierte Element unterstützt keine Texteingabe."
        case .invalidAudioPipeline:
            return "Audio-Pipeline konnte nicht initialisiert werden."
        case let .audioConversionFailed(reason):
            return "Audio-Konvertierung fehlgeschlagen: \(reason)"
        case .audioBufferUnavailable:
            return "Audio-Puffer konnte nicht erstellt oder gelesen werden."
        case .unsafePasteFallback:
            return
                "Paste-Fallback wurde blockiert, weil der Fokus nicht mehr auf der ursprünglichen Ziel-App liegt."
        case let .audioRetentionCleanupFailed(failures):
            return "Audio-Aufbewahrung konnte nicht vollständig bereinigt werden: \(failures.joined(separator: "; "))"
        case let .pendingDeletionCleanupFailed(failures):
            return "Ausstehende Diktatlöschungen konnten nicht vollständig abgeschlossen werden: \(failures.joined(separator: "; "))"
        }
    }
}

final class DictationRuntime: @unchecked Sendable {
    var onStatus: ((String) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onDebugEvent: ((String) -> Void)?
    var onTranscript: ((String) -> Void)?
    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)?
    var onSessionActivityChanged: ((Bool) -> Void)?
    /// Mikrofon-/AX-Dialoge oder TCC-Updates: UI soll `authorizationStatus` / AX erneut lesen.
    var onPermissionInteractionFinished: (() -> Void)?

    private var speechRecognitionEngine: SpeechRecognitionEngine =
        SpeechRecognitionEngineFactory.make(for: .whisperCpp)
    private let processQueue = DispatchQueue(label: "wispr.dictation.process", qos: .userInitiated)
    private let insertionQueue = DispatchQueue(label: "wispr.dictation.insert", qos: .userInitiated)
    private let insertionQueueKey = DispatchSpecificKey<Bool>()
    private let capabilityProfiler = CapabilityProfiler()
    private var aiProcessingService = AIProcessingService()
    private let soundFeedbackPlayer = SoundFeedbackPlayer()
    private let sessionLock = NSLock()
    private let permissionService = RuntimePermissionService()
    private let focusedTextTargetService = FocusedTextTargetService()
    private let streamingTextInsertionService = StreamingTextInsertionService()
    private let finalTranscriptDeliveryService = FinalTranscriptDeliveryService()
    private let jobDatabaseURL: URL
    private let audioJournalDirectoryURL: URL
    private let historyFileURL: URL
    private var jobRepository: (any DictationJobRepository)?
    private var audioRetentionPolicy: AudioRetentionPolicy = .immediately
    private var activeJobID: UUID?
    private var activeAttemptID: UUID?
    private var activeReprocessJobID: UUID?
    private var activeReprocessTask: Task<Void, Error>?
    private var audioArtifactCleanupInProgress = false
    private var abortInProgress = false
    private var audioJournalWriter: PCMJournalWriter?
    private var audioJournalBuffer: [Float] = []
    private var audioJournalFailure: PCMJournalWriterError?
    private var journalFinishTask: Task<Void, Never>?
    private var audioJournalFinishTask: Task<Void, Error>?
    private let audioJournalBatchSampleCount = 16_000

    private let audioEngine = AVAudioEngine()
    private var captureBufferGate: AudioCaptureBufferGate?
    private var converter: AVAudioConverter?
    private var audioPreprocessor = AudioPreprocessor()
    private let sessionState = SynchronizedSessionState()
    private var runningLocale: Locale = Locale(identifier: "de_DE")
    private var target: LockedTextTarget?
    private var isRunning: Bool {
        isRunning(state: sessionState.snapshot().state)
    }
    private func isRunning(state: SessionState) -> Bool {
        switch state {
        case .recording, .transcribingStreaming, .finalizing, .inserting:
            return true
        default:
            return false
        }
    }
    private var isStarting: Bool { isStarting(state: sessionState.snapshot().state) }
    private func isStarting(state: SessionState) -> Bool { state == .armingTarget }
    private var runningMode: DictationMode? {
        runningMode(sessionState.snapshot().mode)
    }
    private func runningMode(_ mode: SessionMode?) -> DictationMode? {
        switch mode {
        case .finalizeInsert: return .finalize
        case .streamingInsert: return .streaming
        case nil: return nil
        }
    }
    private var startTask: Task<Void, Never>?
    private var runtimePrepared = false
    private var latestInsertedPreview = ""
    private var stableCommitter = StreamingCommitStabilizer(stabilityThreshold: 2)
    private let textProcessor = DictationTextProcessor()
    private var snippetMatcher: DefaultSnippetMatcher?
    private var loadedModelPath: URL?
    private var loadedConfig: ASRConfig?
    private var runtimePreparationTask: Task<Void, Never>?
    private var runtimePreparationGeneration: UUID?
    private var currentOptions: DictationStartOptions?
    private var voiceModelActiveDuration: VoiceModelActiveDuration = .oneMinute
    private var waitingForInsertionTarget = false
    private var pendingStreamingInsertionTask: Task<Void, Never>?
    /// A single worker consumes the newest pending update; it never blocks audio callbacks.
    private var runtimeUnloadTask: Task<Void, Never>?
    private var speechActivityDetected = false
    private var speechChunkStreak = 0
    private var maxObservedRMS: Float = 0
    private var maxObservedPeak: Float = 0
    private var lastRecoverableInsertDiagnosticAt: Date?
    private var liveAIProcessingCooldownUntil: Date?
    private var liveInsertionGeneration: UInt64 = 0
    private var latestLiveInsertionVersion: LiveInsertionVersion?
    private var liveInsertionSubmissionTask: Task<Void, Never>?
    private lazy var liveInsertionCoordinator = LiveInsertionCoordinator(
        process: { [weak self] request in
            guard let self else {
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: request.text)
            }
            return await self.processLiveTextIfNeeded(request)
        },
        deliver: { [weak self] result in
            guard let self,
                  self.isLiveInsertionGenerationCurrent(result.generation)
            else { return }
            await self.enqueueLivePatchInsertion(result)
        })
    private var lastLiveAIFailureDiagnosticAt: Date?
    private var lastLiveAIFailureMessage: String?
    private var accessibilityPermissionGranted = false
    private var pausedMediaAppIdentifiers: Set<String> = []
    private let pendingInsertionTimeoutNanoseconds: UInt64 = 5_000_000_000
    private let pendingInsertionPollNanoseconds: UInt64 = 150_000_000
    private let speechRMSActivationThreshold: Float = 0.008
    private let speechRMSReleaseThreshold: Float = 0.004
    private let speechPeakActivationThreshold: Float = 0.028
    private let speechPeakReleaseThreshold: Float = 0.014
    private let speechActivationChunkCount = 2

    private let reprocessingOperation: (@Sendable (UUID) async throws -> Void)?
    private let microphonePermissionOperation: (@Sendable () async -> Bool)?

    init(
        storageRootDirectory: URL? = nil,
        reprocessingOperation: (@Sendable (UUID) async throws -> Void)? = nil,
        microphonePermissionOperation: (@Sendable () async -> Bool)? = nil
    ) {
        self.reprocessingOperation = reprocessingOperation
        self.microphonePermissionOperation = microphonePermissionOperation
        insertionQueue.setSpecific(key: insertionQueueKey, value: true)
        jobDatabaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(
            rootDirectory: storageRootDirectory)
        audioJournalDirectoryURL = AppShellStoragePaths.audioJournalDirectoryURL(
            rootDirectory: storageRootDirectory)
        historyFileURL = AppShellStoragePaths.historyStorageURL(rootDirectory: storageRootDirectory)
    }

    private func withSessionLock<T>(_ work: () throws -> T) rethrows -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return try work()
    }

    private func openJobRepository() throws -> any DictationJobRepository {
        if let repository = withSessionLock({ jobRepository }) { return repository }
        let repository = try SQLiteDictationJobRepository(databaseURL: jobDatabaseURL)
        return withSessionLock {
            if let existing = jobRepository { return existing }
            jobRepository = repository
            return repository
        }
    }

    private func beginDurableJob(options: DictationStartOptions, runtimeMode: DictationMode) throws {
        guard let sessionID = sessionState.snapshot().sessionID else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let repository = try openJobRepository()
        try SecurePersistence.ensureDirectory(audioJournalDirectoryURL)

        let now = Date()
        let jobID = UUID()
        let attemptID = UUID()
        let configuration = try makeConfigurationSnapshot(options: options)
        let job = DictationJob(
            id: jobID,
            createdAt: now,
            updatedAt: now,
            state: .capturing,
            activeResultRevisionID: nil)
        let attempt = DictationProcessingAttempt(
            id: attemptID,
            jobID: jobID,
            pipeline: runtimeMode == .streaming ? .live : .finalize,
            state: .running,
            configuration: configuration,
            createdAt: now,
            updatedAt: now,
            checkpointStage: "capture",
            checkpointOffset: 0,
            failureMessage: nil)

        try repository.createJobAndAttempt(job: job, attempt: attempt)

        withSessionLock {
            activeJobID = jobID
            activeAttemptID = attemptID
            audioJournalFailure = nil
        }

        let journalURL = audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString).f32", isDirectory: false)
        let writer = try PCMJournalWriter(
            fileURL: journalURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: audioJournalBatchSampleCount,
            checkpointHandler: { checkpoint in
                try repository.updateAudioCheckpoint(
                    attemptID: attemptID, sampleOffset: checkpoint.sampleOffset, updatedAt: Date())
            },
            failureHandler: { [weak self] error in
                self?.handleAudioJournalFailure(error, jobID: jobID, sessionID: sessionID)
            })
        withSessionLock {
            audioJournalFinishTask = nil
            audioJournalWriter = writer
        }
        publishDebug("journal.started job=\(jobID.uuidString)")
    }

    private func makeConfigurationSnapshot(
        options: DictationStartOptions
    ) throws -> DictationConfigurationSnapshot {
        guard let config = withSessionLock({ loadedConfig }) else {
            throw ASREngineError.modelNotLoaded
        }
        let descriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true)
        let aiModel = aiProcessingService.catalog().model(
            id: options.aiProcessing.selectedModelID)
        let modelRevision = NativeVoiceModelBundle.all.first(where: {
                $0.modelID == options.selectedVoiceModelID
            })?.revision
        return DictationConfigurationSnapshotFactory().make(
            from: DictationConfigurationSnapshotInput(
                selectedVoiceProviderID: options.selectedVoiceProviderID,
                selectedVoiceModelID: options.selectedVoiceModelID,
                voiceModel: descriptor,
                modelRevision: modelRevision,
                languageCode: options.language.rawValue,
                asrConfig: config,
                audioProcessing: options.audioProcessing,
                snippetRules: options.snippetRules,
                dictionaryTerms: options.dictionaryTerms,
                aiProcessing: options.aiProcessing,
                aiModel: aiModel,
                asrPrompt: options.asrInitialPrompt,
                liveContextText: options.liveContextText,
                finalContextText: options.finalContextText))
    }

    private func updateDurableState(
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String? = nil,
        failureMessage: String?
    ) throws {
        guard let (repository, jobID, attemptID) = withSessionLock({ () -> (any DictationJobRepository, UUID, UUID)? in
            guard let repository = jobRepository, let jobID = activeJobID, let attemptID = activeAttemptID else {
                return nil
            }
            return (repository, jobID, attemptID)
        }) else { return }

        try repository.transitionJobAndAttempt(
            jobID: jobID, attemptID: attemptID, jobState: jobState,
            attemptState: attemptState, checkpointStage: checkpointStage,
            failureMessage: failureMessage, updatedAt: Date())
    }

    private func persistFinalResult(_ transcript: String) throws -> UUID? {
        guard let (repository, jobID, attemptID) = withSessionLock({ () -> (any DictationJobRepository, UUID, UUID)? in
            guard let repository = jobRepository, let jobID = activeJobID, let attemptID = activeAttemptID else {
                return nil
            }
            return (repository, jobID, attemptID)
        }) else { return nil }

        _ = try repository.appendResultRevision(
            jobID: jobID,
            attemptID: attemptID,
            transcript: transcript,
            createdAt: Date())
        applyAudioRetention(jobID: jobID)
        withSessionLock {
            activeJobID = nil
            activeAttemptID = nil
        }
        return jobID
    }

    func deleteHistoryJob(id: UUID) throws {
        let repository = try openJobRepository()
        guard !withSessionLock({ activeJobID == id || activeReprocessJobID == id }) else {
            throw JobPersistenceError.invalidData("Ein aktives Diktat kann nicht aus der History gelöscht werden.")
        }

        guard !FileManager.default.fileExists(atPath: historyFileURL.path) else {
            throw JobPersistenceError.invalidData(
                "Der alte Verlauf ist noch nicht vollständig übernommen. Bitte die Migration zuerst abschließen.")
        }

        // A legacy backup contains the entire old history, including the entry being deleted.
        try LegacyHistoryBackup.removeAll(sourceURL: historyFileURL, fileManager: .default)

        let hasDurableJob: Bool
        do {
            try repository.beginJobDeletion(id: id, updatedAt: Date())
            hasDurableJob = true
        } catch JobPersistenceError.notFound {
            hasDurableJob = false
        }

        try removeAudioJournalThrowing(jobID: id)
        guard hasDurableJob else { return }
        do {
            try repository.deleteJob(id: id)
        } catch JobPersistenceError.notFound {
            // A concurrent recovery sweep may have completed this idempotent deletion.
        }
    }

    func cleanupPendingJobDeletions() throws -> [UUID] {
        let repository = try openJobRepository()
        let pendingJobs = try repository.listJobs(limit: Int.max).filter { $0.state == .deleting }
        var completedIDs: [UUID] = []
        var failures: [String] = []
        for job in pendingJobs {
            do {
                try removeAudioJournalThrowing(jobID: job.id)
                try repository.deleteJob(id: job.id)
                completedIDs.append(job.id)
            } catch JobPersistenceError.notFound {
                completedIDs.append(job.id)
            } catch {
                failures.append("\(job.id.uuidString): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else {
            throw DictationRuntimeError.pendingDeletionCleanupFailed(failures)
        }
        return completedIDs
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        let cleanupStarted = withSessionLock { () -> Bool in
            let session = sessionState.snapshot()
            guard !isRunning(state: session.state), !isStarting(state: session.state),
                  activeJobID == nil, activeReprocessJobID == nil,
                  !audioArtifactCleanupInProgress
            else { return false }
            audioArtifactCleanupInProgress = true
            return true
        }
        guard cleanupStarted else {
            throw JobPersistenceError.invalidData(
                "Audioartefakte können während eines aktiven Diktats nicht bereinigt werden.")
        }
        defer { withSessionLock { audioArtifactCleanupInProgress = false } }
        guard FileManager.default.fileExists(atPath: audioJournalDirectoryURL.path) else {
            return 0
        }

        let repository = try openJobRepository()
        let jobIDs = Set(try repository.listJobs(limit: Int.max).map(\.id))
        let files = try FileManager.default.contentsOfDirectory(
            at: audioJournalDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        var removedCount = 0

        for fileURL in files {
            switch fileURL.pathExtension.lowercased() {
            case "f32":
                let fileName = fileURL.deletingPathExtension().lastPathComponent
                guard let jobID = UUID(uuidString: fileName), !jobIDs.contains(jobID) else {
                    continue
                }
                try FileManager.default.removeItem(at: fileURL)
                removedCount += 1
            case "wav":
                let fileName = fileURL.deletingPathExtension().lastPathComponent
                guard isTemporaryFinalizationWAV(fileName) else { continue }
                try FileManager.default.removeItem(at: fileURL)
                removedCount += 1
            default:
                continue
            }
        }
        return removedCount
    }

    private func isTemporaryFinalizationWAV(_ fileName: String) -> Bool {
        let jobIDEnd = fileName.index(fileName.startIndex, offsetBy: min(36, fileName.count))
        guard fileName.distance(from: fileName.startIndex, to: jobIDEnd) == 36,
              UUID(uuidString: String(fileName[..<jobIDEnd])) != nil
        else { return false }
        let suffix = fileName[jobIDEnd...]
        guard suffix.first == "-" else { return false }
        return UUID(uuidString: String(suffix.dropFirst())) != nil
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try openJobRepository().interruptOrphanedJobs(updatedAt: Date())
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        let repository = try openJobRepository()
        let fileManager = FileManager.default
        let journalNames: Set<String>
        if fileManager.fileExists(atPath: audioJournalDirectoryURL.path) {
            journalNames = Set(try fileManager.contentsOfDirectory(atPath: audioJournalDirectoryURL.path))
        } else {
            journalNames = []
        }
        let activeHistoryJobIDs = try repository.activeHistoryJobIDs()
        return try repository.listRecoveryJobs().compactMap { job in
            let journalName = "\(job.id.uuidString).f32"
            let audioURL = audioJournalDirectoryURL
                .appendingPathComponent(journalName, isDirectory: false)
            let hasAudioJournal = journalNames.contains(journalName)
            let hasActiveResult = activeHistoryJobIDs.contains(job.id)
            guard job.state != .completed || hasAudioJournal || hasActiveResult else { return nil }
            let attempts = try repository.listAttempts(jobID: job.id)
            guard let attempt = attempts.max(by: { $0.updatedAt < $1.updatedAt }) else { return nil }
            let hasActiveTranscript = attempt.configuration.pipelineVersion > 0 && hasActiveResult
            let byteOffset = attempt.checkpointOffset.multipliedReportingOverflow(by: 4)
            let audioAvailable: Bool
            if !byteOffset.overflow, hasAudioJournal,
               let attributes = try? fileManager.attributesOfItem(atPath: audioURL.path),
               let fileSize = attributes[.size] as? NSNumber {
                audioAvailable = fileSize.int64Value >= byteOffset.partialValue && byteOffset.partialValue > 0
            } else {
                audioAvailable = false
            }
            guard job.state != .completed || audioAvailable || hasActiveTranscript else { return nil }
            return RecoverableDictationSummary(
                id: job.id,
                createdAt: job.createdAt,
                state: job.state,
                modelID: attempt.configuration.modelID,
                languageCode: attempt.configuration.languageCode,
                confirmedSampleCount: attempt.checkpointOffset,
                hasConfirmedAudio: audioAvailable,
                canReprocessText: hasActiveTranscript,
                failureMessage: attempt.failureMessage)
        }
    }

    func reprocessDictation(jobID: UUID) async throws {
        let task = withSessionLock { () -> Task<Void, Error>? in
            let session = sessionState.snapshot()
            guard !audioArtifactCleanupInProgress,
                  activeReprocessJobID == nil, activeJobID == nil,
                  !isStarting(state: session.state), !isRunning(state: session.state)
            else {
                return nil
            }
            activeReprocessJobID = jobID
            let task = Task { [self] in
                defer {
                    withSessionLock {
                        activeReprocessJobID = nil
                        activeReprocessTask = nil
                    }
                }
                if let reprocessingOperation {
                    try await reprocessingOperation(jobID)
                    try Task.checkCancellation()
                } else {
                    try await performReprocessing(jobID: jobID)
                }
            }
            activeReprocessTask = task
            return task
        }
        guard let task else {
            throw JobPersistenceError.invalidData("Ein anderes Diktat oder eine Wiederverarbeitung läuft bereits.")
        }
        try await withTaskCancellationHandler {
            if Task.isCancelled { task.cancel() }
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performReprocessing(jobID: UUID) async throws {
        try Task.checkCancellation()
        let repository = try openJobRepository()
        let job = try repository.job(id: jobID)
        let sourceAttempts = try repository.listAttempts(jobID: jobID)
        guard let sourceAttempt = sourceAttempts.max(by: { $0.updatedAt < $1.updatedAt }) else {
            throw JobPersistenceError.invalidData("Für dieses Diktat gibt es keinen Verarbeitungssnapshot.")
        }
        let audioURL = audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString).f32", isDirectory: false)
        let temporaryWAVURL = audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString)-\(UUID().uuidString).wav", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: temporaryWAVURL) }

        let activeTranscript = try repository.resultRevisions(jobID: jobID).first(where: \.isActive)
        let expectedByteCount = sourceAttempt.checkpointOffset.multipliedReportingOverflow(by: 4)
        let hasConfirmedAudio: Bool
        if !expectedByteCount.overflow, sourceAttempt.checkpointOffset > 0,
           let audioAttributes = try? FileManager.default.attributesOfItem(atPath: audioURL.path),
           let audioFileSize = audioAttributes[.size] as? NSNumber {
            hasConfirmedAudio = audioFileSize.int64Value >= expectedByteCount.partialValue
        } else {
            hasConfirmedAudio = false
        }
        let canReprocessText = sourceAttempt.configuration.pipelineVersion > 0
            && activeTranscript != nil
        guard hasConfirmedAudio || canReprocessText else {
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
            checkpointStage: hasConfirmedAudio ? "asr" : "text",
            checkpointOffset: sourceAttempt.checkpointOffset,
            failureMessage: nil)
        try repository.beginAttempt(attempt, updatedAt: startedAt)

        do {
            try Task.checkCancellation()
            let recognition: FinalTranscript?
            var transcript: String
            if hasConfirmedAudio {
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
                try Task.checkCancellation()
                let (engine, modelURL, config) = try reprocessingEngine(for: sourceAttempt.configuration)
                defer { engine.releaseResources() }
                try await engine.prepare(modelAt: modelURL, config: config)
                try Task.checkCancellation()
                let final = try await engine.transcribeFile(
                    url: temporaryWAVURL,
                    configuration: config)
                recognition = final
                transcript = textProcessor.normalize(final.text)
            } else {
                recognition = nil
                transcript = textProcessor.normalize(activeTranscript?.transcript ?? "")
            }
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
            transcript = snippetMatcher.applyToFinal(transcript, locale: locale)

            let aiSettings = try reprocessingAIConfiguration(snapshot)
            let processingOutcome: AIProcessingOutcome
            if aiSettings.applyToFinalResult {
                processingOutcome = await withSessionLock { aiProcessingService }.process(
                    AIProcessingRequest(
                        text: transcript,
                        stage: .final,
                        locale: locale,
                        configuration: aiSettings,
                        appContextText: snapshot.finalPromptContext,
                        dictionaryTerms: snapshot.dictionaryTerms))
            } else {
                processingOutcome = .bypassed(
                    text: transcript,
                    reason: "Final AI processing is disabled in the saved attempt settings.")
            }
            try Task.checkCancellation()
            transcript = textProcessor.sanitize(processingOutcome.text, stage: .final)
            guard !transcript.isEmpty else {
                throw JobPersistenceError.invalidData("Die Wiederverarbeitung ergab keinen Transkripttext.")
            }

            _ = try repository.appendResultRevision(
                jobID: jobID,
                attemptID: attempt.id,
                transcript: transcript,
                createdAt: Date())
            applyAudioRetention(jobID: jobID)
            publishFinalTranscript(
                FinalTranscriptEvent(
                    text: transcript,
                    languageCode: recognition?.language ?? snapshot.languageCode,
                    mode: sourceAttempt.pipeline == .live ? .streaming : .finalize,
                    deliveryOutcome: .historyOnlyNoTarget,
                    jobID: jobID))
            emitProcessingDiagnosticIfNeeded(processingOutcome, stage: .final)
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
        let backend = try SpeechRecognitionEngineFactory.backend(for: descriptor)
        let modelURL: URL
        switch backend {
        case .nemoSpeech:
            modelURL = try VoiceModelInstaller.parakeetModelURL(fileName: modelFileName)
        case .fluidAudio:
            modelURL = try VoiceModelInstaller.nativeModelURL(modelID: descriptor.id)
        default:
            let runtime = try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
                bundle: .main,
                appName: "WisprLocal")
            modelURL = runtime.modelsDirectoryURL.appendingPathComponent(modelFileName)
        }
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
            modelID: modelFileName,
            backend: backend,
            maximumRecordingDurationSeconds: snapshot.asrOptions.maximumRecordingDurationSeconds,
            latencyProfile: latency,
            threadCount: snapshot.asrOptions.effectiveThreadCount,
            beamSize: snapshot.asrOptions.effectiveBeamSize,
            chunkMilliseconds: snapshot.asrOptions.effectiveChunkMilliseconds)
        return (SpeechRecognitionEngineFactory.make(for: backend), modelURL, config)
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

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] {
        let repository = try openJobRepository()
        return try repository.listActiveHistoryResults().map { result in
            TranscriptHistoryEntry(
                id: result.jobID,
                createdAt: result.createdAt,
                text: result.transcript,
                languageCode: result.languageCode,
                mode: result.pipeline == .live ? "streaming" : "finalize")
        }
    }

    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int {
        let repository = try openJobRepository()
        let records = entries.map {
            LegacyTranscriptRecord(
                id: $0.id,
                createdAt: $0.createdAt,
                transcript: $0.text,
                languageCode: $0.languageCode,
                mode: $0.mode
            )
        }
        return try repository.importLegacyHistory(records)
    }

    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        withSessionLock { audioRetentionPolicy = policy }
        Task { [weak self] in
            guard let self else { return }
            do {
                try self.cleanupCompletedAudioJournals(policy: policy, now: Date())
            } catch {
                self.publishDiagnostic(error.localizedDescription)
            }
        }
    }

    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws {
        let repository = try openJobRepository()
        let completedJobs = try repository.listJobs(limit: Int.max).filter { $0.state == .completed }
        var failures: [String] = []
        for job in completedJobs {
            guard let activeRevision = try repository.resultRevisions(jobID: job.id)
                .first(where: \.isActive)
            else {
                failures.append("\(job.id.uuidString): abgeschlossener Job ohne aktive Ergebnisversion")
                continue
            }
            guard !policy.retainsAudio(completedAt: activeRevision.createdAt, now: now) else { continue }
            do {
                try removeAudioJournalThrowing(jobID: job.id)
            } catch {
                failures.append("\(job.id.uuidString): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else {
            throw DictationRuntimeError.audioRetentionCleanupFailed(failures)
        }
    }

    private func discardDurableJob() throws {
        guard let (repository, jobID) = withSessionLock({ () -> (any DictationJobRepository, UUID)? in
            guard let repository = jobRepository, let jobID = activeJobID else { return nil }
            return (repository, jobID)
        }) else { return }
        try repository.deleteJob(id: jobID)
        removeAudioJournal(jobID: jobID)
        withSessionLock {
            activeJobID = nil
            activeAttemptID = nil
        }
    }

    private func removeAudioJournal(jobID: UUID) {
        do {
            try removeAudioJournalThrowing(jobID: jobID)
        } catch {
            publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    private func removeAudioJournalThrowing(jobID: UUID) throws {
        let audioURL = audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString).f32", isDirectory: false)
        if FileManager.default.fileExists(atPath: audioURL.path) {
            try FileManager.default.removeItem(at: audioURL)
        }
    }

    private func applyAudioRetention(jobID: UUID) {
        let policy = withSessionLock { audioRetentionPolicy }
        guard !policy.retainsAudio(completedAt: Date(), now: Date()) else { return }
        removeAudioJournal(jobID: jobID)
    }

    private func handleAudioJournalFailure(
        _ error: PCMJournalWriterError, jobID: UUID, sessionID: UUID
    ) {
        let belongsToCurrentJob = withSessionLock { () -> Bool in
            guard activeJobID == jobID else { return false }
            audioJournalFailure = error
            return true
        }
        guard belongsToCurrentJob else { return }
        publishDiagnostic("Audiojournal fehlgeschlagen: \(error.localizedDescription)")
        Task { [weak self] in
            self?.abortSession(
                reason: "Audiojournal fehlgeschlagen: \(error.localizedDescription)",
                requiredActiveSession: sessionID)
        }
    }

    private func flushAudioJournalBuffer() throws {
        guard let writer = withSessionLock({ audioJournalWriter }) else { return }
        guard !audioJournalBuffer.isEmpty else { return }
        try writer.enqueue(samples: audioJournalBuffer)
        audioJournalBuffer.removeAll(keepingCapacity: true)
    }

    private func flushAudioConverterTail() throws {
        guard let converter, withSessionLock({ audioJournalWriter != nil }) else { return }
        let tail = try drainCapturedAudio(converter: converter)
        if !tail.isEmpty { try appendToAudioJournal(tail) }
        self.converter = nil
    }

    private func appendToAudioJournal(_ samples: [Float]) throws {
        guard let writer = withSessionLock({ audioJournalWriter }) else {
            throw PCMJournalWriterError.writerClosed
        }
        var sourceOffset = 0
        while sourceOffset < samples.count {
            let availableCapacity = audioJournalBatchSampleCount - audioJournalBuffer.count
            let sampleCount = min(availableCapacity, samples.count - sourceOffset)
            let sourceEnd = sourceOffset + sampleCount
            audioJournalBuffer.append(contentsOf: samples[sourceOffset..<sourceEnd])
            sourceOffset = sourceEnd

            if audioJournalBuffer.count == audioJournalBatchSampleCount {
                try writer.enqueue(samples: audioJournalBuffer)
                audioJournalBuffer.removeAll(keepingCapacity: true)
            }
        }
    }

    private func finishAudioJournal() async throws {
        let task = withSessionLock { () -> Task<Void, Error>? in
            if let audioJournalFinishTask { return audioJournalFinishTask }
            guard let writer = audioJournalWriter else { return nil }
            let task = Task { [weak self] in
                guard let self else { throw DictationRuntimeError.invalidAudioPipeline }
                var failures: [String] = []
                do {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        self.processQueue.async { [weak self] in
                            guard let self else {
                                continuation.resume(throwing: DictationRuntimeError.invalidAudioPipeline)
                                return
                            }
                            do {
                                try self.flushAudioConverterTail()
                                try self.flushAudioJournalBuffer()
                                continuation.resume()
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                } catch {
                    failures.append(error.localizedDescription)
                }
                do {
                    try await writer.finish()
                } catch {
                    failures.append(error.localizedDescription)
                }
                self.withSessionLock {
                    if self.audioJournalWriter === writer {
                        self.audioJournalWriter = nil
                    }
                }
                if let journalFailure = self.withSessionLock({ self.audioJournalFailure }),
                   !failures.contains(journalFailure.localizedDescription) {
                    failures.append(journalFailure.localizedDescription)
                }
                guard failures.isEmpty else {
                    throw NSError(
                        domain: "DictationRuntime.AudioJournal",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: " | ")])
                }
            }
            audioJournalFinishTask = task
            return task
        }
        try await task?.value
    }

    private func transcribeFinalizedAudioJournal() async throws -> FinalTranscript {
        guard let (repository, jobID, attemptID, engine, asrConfig) = withSessionLock({ () -> (
            any DictationJobRepository, UUID, UUID, any SpeechRecognitionEngine, ASRConfig
        )? in
            guard let repository = jobRepository,
                  let jobID = activeJobID,
                  let attemptID = activeAttemptID,
                  let asrConfig = loadedConfig
            else { return nil }
            return (repository, jobID, attemptID, speechRecognitionEngine, asrConfig)
        }) else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let attempt = try repository.attempt(id: attemptID)
        let journalURL = audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString).f32", isDirectory: false)
        let temporaryWAVURL = audioJournalDirectoryURL
            .appendingPathComponent("\(jobID.uuidString)-\(UUID().uuidString).wav", isDirectory: false)
        defer {
            if FileManager.default.fileExists(atPath: temporaryWAVURL.path) {
                do {
                    try FileManager.default.removeItem(at: temporaryWAVURL)
                } catch {
                    publishDiagnostic("Temporäre Finalisierungsdatei konnte nicht entfernt werden: \(error.localizedDescription)")
                }
            }
        }
        let savedAudio = attempt.configuration.audioProcessing
        return try await JournalFinalTranscriptionService().transcribe(
            engine: engine,
            journalURL: journalURL,
            confirmedSampleCount: attempt.checkpointOffset,
            temporaryWAVURL: temporaryWAVURL,
            audioConfiguration: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: savedAudio.inputLevelCompensationEnabled,
                silenceRemovalEnabled: savedAudio.silenceRemovalEnabled,
                dynamicNormalizationEnabled: savedAudio.dynamicNormalizationEnabled,
                noiseSuppressionLevel: savedAudio.noiseSuppressionLevel),
            asrConfiguration: asrConfig)
    }

    private func finishJournalAndClearSession() {
        withSessionLock {
            guard journalFinishTask == nil else { return }
            journalFinishTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.withSessionLock {
                        self.activeJobID = nil
                        self.activeAttemptID = nil
                        self.audioJournalFailure = nil
                        self.journalFinishTask = nil
                    }
                }
                do {
                    try await self.finishAudioJournal()
                } catch {
                    self.publishDiagnostic("Audiojournal konnte nicht geschlossen werden: \(error.localizedDescription)")
                }
            }
        }
    }

    /// The hotkey cancellation path stays synchronous; app termination must await an async drain entry point.
    private func waitForJournalFinish() async {
        let task = withSessionLock { journalFinishTask }
        await task?.value
    }

    @discardableResult
    private func handleSessionEvent(_ event: SessionEvent) -> SessionEventDisposition {
        sessionState.handle(event)
    }

    private func updateTargetAvailability(_ target: LockedTextTarget?) {
        let snapshot = sessionState.snapshot()
        guard let sessionID = snapshot.sessionID else { return }
        let bindingID = target == nil ? nil : (snapshot.targetBindingID ?? UUID())
        _ = sessionState.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID))
    }

    private func publishPermissionInteractionFinished() {
        DispatchQueue.main.async { [weak self] in
            self?.onPermissionInteractionFinished?()
        }
    }

    func prepareRuntime() {
        cancelRuntimeUnloadTask()
        publishDebug("runtime.prepare.begin")

        do {
            _ = try prepareInstalledRuntime()
        } catch {
            publishStatus("Error")
            publishDiagnostic("ASR init failed: \(error.localizedDescription)")
            publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
        }
    }

    func prepareRuntimeIfModelAvailable() {
        cancelRuntimeUnloadTask()
        publishDebug("runtime.prepare.begin")

        do {
            let runtime = try prepareInstalledRuntime()
            let preparationState = withSessionLock {
                (isPrepared: runtimePrepared, isPreparing: runtimePreparationGeneration != nil)
            }
            guard !preparationState.isPrepared, !preparationState.isPreparing else { return }
            let bootstrapModel = runtime.modelsDirectoryURL.appendingPathComponent(
                runtime.defaultModelFileName)
            guard FileManager.default.fileExists(atPath: bootstrapModel.path) else {
                publishDiagnostic("Standard speech model is not installed yet.")
                publishDebug("runtime.prepare.skip model_missing=\(runtime.defaultModelFileName)")
                return
            }
            let bootstrapConfig = ASRConfig(
                languageHint: "de",
                initialPrompt: nil,
                translationMode: .original,
                modelID: runtime.defaultModelFileName,
                backend: .whisperCpp,
                latencyProfile: .streaming,
                threadCount: max(2, ProcessInfo.processInfo.activeProcessorCount / 2),
                beamSize: 1,
                chunkMilliseconds: 280
            )
            let engine = speechRecognitionEngine
            let generation = UUID()
            withSessionLock { runtimePreparationGeneration = generation }
            let task = Task { [weak self] in
                guard let self else { return }
                do {
                    try await engine.prepare(modelAt: bootstrapModel, config: bootstrapConfig)
                    guard !Task.isCancelled else { return }
                    let didPrepareCurrentEngine = self.withSessionLock {
                        guard self.runtimePreparationGeneration == generation else { return false }
                        guard self.speechRecognitionEngine === engine else {
                            self.runtimePreparationTask = nil
                            self.runtimePreparationGeneration = nil
                            return false
                        }
                        self.loadedModelPath = bootstrapModel
                        self.loadedConfig = bootstrapConfig
                        self.runtimePrepared = true
                        self.runtimePreparationTask = nil
                        self.runtimePreparationGeneration = nil
                        return true
                    }
                    guard didPrepareCurrentEngine else { return }
                    self.bindEngineCallbacks()
                    self.publishDiagnostic("ASR runtime ready (standard model loaded).")
                    self.publishDebug("runtime.prepare.ready model=\(bootstrapModel.lastPathComponent)")
                    self.scheduleRuntimeUnloadIfNeeded()
                } catch {
                    self.withSessionLock {
                        guard self.runtimePreparationGeneration == generation else { return }
                        self.runtimePreparationTask = nil
                        self.runtimePreparationGeneration = nil
                    }
                    engine.releaseResources()
                    self.publishStatus("Error")
                    self.publishDiagnostic("ASR init failed: \(error.localizedDescription)")
                    self.publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
                }
            }
            withSessionLock {
                if runtimePreparationGeneration == generation {
                    runtimePreparationTask = task
                }
            }
        } catch {
            publishStatus("Error")
            publishDiagnostic("ASR init failed: \(error.localizedDescription)")
            publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
        }
    }

    private func prepareInstalledRuntime() throws -> InstalledWhisperRuntime {
        let runtime = try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
            bundle: .main,
            appName: "WisprLocal"
        )
        try BundledWhisperRuntimeInstaller.validateRuntimeCLI(
            at: runtime.cliURL,
            timeout: 5
        )
        publishDiagnostic("ASR CLI runtime ready.")
        publishDebug("runtime.prepare.cli_synced")
        return runtime
    }

    func setVoiceModelActiveDuration(_ duration: VoiceModelActiveDuration) {
        withSessionLock {
            voiceModelActiveDuration = duration
        }

        publishDebug("runtime.voiceModel.duration=\(duration.rawValue)")
        if !withSessionLock({ isRunning }) {
            scheduleRuntimeUnloadIfNeeded()
        }
    }

    func toggle(options: DictationStartOptions) {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state))
        }

        if snapshot.isStarting {
            cancelActiveSession()
            publishStatus("Idle")
            publishDiagnostic("Start wurde abgebrochen.")
            return
        }

        if snapshot.isRunning {
            Task {
                await stop()
            }
            return
        }

        start(options: options)
    }

    func cancel() {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state))
        }

        guard snapshot.isStarting || snapshot.isRunning else {
            publishDiagnostic(DictationRuntimeError.notRunning.localizedDescription)
            return
        }

        publishDebug("dictation.cancel.begin")
        cancelActiveSession()
        publishStatus("Idle")
        publishDiagnostic("Diktat wurde abgebrochen.")
        publishDebug("dictation.cancel.completed")
    }

    func finishDictationAndPrepareForTermination() async {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state),
                startTask: startTask)
        }
        if snapshot.isRunning {
            await stop()
        } else if snapshot.isStarting {
            cancelActiveSession()
            await snapshot.startTask?.value
        }
        await waitForJournalFinish()
    }

    func saveDictationAndPrepareForTermination() async {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state),
                startTask: startTask)
        }
        if snapshot.isStarting || snapshot.isRunning {
            cancelActiveSession()
            await snapshot.startTask?.value
        }
        await waitForJournalFinish()
    }

    private func cancelActiveSession() {
        invalidateLiveInsertionTasks()
        drainLiveInsertionQueue()
        let pendingStartTask = withSessionLock { startTask }
        pendingStartTask?.cancel()
        speechRecognitionEngine.cancelStreaming()
        if let sessionID = sessionState.snapshot().sessionID {
            _ = handleSessionEvent(.cancelRequested(sessionID: sessionID))
        }
        do {
            try updateDurableState(
                jobState: .interrupted,
                attemptState: .interrupted,
                failureMessage: nil)
        } catch {
            publishDiagnostic("Diktatstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        stopAudioCapture()
        processQueue.sync {}
        do {
            try processQueue.sync {
                try flushAudioConverterTail()
                try flushAudioJournalBuffer()
            }
        } catch {
            publishDiagnostic("Gesichertes Audio konnte nicht vollständig geschrieben werden: \(error.localizedDescription)")
        }
        cleanupSession()
        if pendingStartTask == nil {
            finishJournalAndClearSession()
        }
    }

    func start(options: DictationStartOptions) {
        publishDebug(
            "dictation.start.requested mode=\(options.mode == .streaming ? "streaming" : "finalize") language=\(options.language.rawValue) translation=\(options.translationOutput.rawValue) performance=\(options.performance.rawValue)"
        )
        let startDecision = withSessionLock { () -> (String?, Task<Void, Error>?) in
            let sessionSnapshot = sessionState.snapshot()
            if audioArtifactCleanupInProgress {
                return ("Die lokale Wiederherstellung wird noch vorbereitet. Bitte kurz warten.", nil)
            }
            if isRunning(state: sessionSnapshot.state) {
                return (DictationRuntimeError.alreadyRunning.localizedDescription, nil)
            }
            if isStarting(state: sessionSnapshot.state) {
                return ("Diktat startet bereits.", nil)
            }
            let sessionID = UUID()
            let mode: SessionMode = options.mode == .streaming ? .streamingInsert : .finalizeInsert
            guard sessionState.handle(.startRequested(sessionID: sessionID, mode: mode)) == .applied else {
                return ("Diktat kann aufgrund eines ungültigen Sitzungszustands nicht gestartet werden.", nil)
            }
            return (nil, activeReprocessTask)
        }

        if let startPermissionMessage = startDecision.0 {
            publishDiagnostic(startPermissionMessage)
            return
        }

        startDecision.1?.cancel()

        cancelRuntimeUnloadTask()

        startTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.withSessionLock {
                    self.startTask = nil
                }
            }

            if let reprocessTask = startDecision.1 {
                _ = try? await reprocessTask.value
            }
            await self.waitForJournalFinish()
            guard !Task.isCancelled else { return }
            let micGranted = await requestMicrophonePermission()
            guard !Task.isCancelled else { return }
            publishPermissionInteractionFinished()
            self.publishDebug("permissions.microphone granted=\(micGranted)")
            guard micGranted else {
                if let sessionID = self.sessionState.snapshot().sessionID {
                    _ = handleSessionEvent(
                        .permissionChanged(sessionID: sessionID, granted: false))
                }
                publishStatus("Error")
                publishDiagnostic(
                    DictationRuntimeError.microphonePermissionDenied.localizedDescription)
                self.sessionState.reset()
                return
            }

            do {
                let requiresDirectInsertion =
                    options.mode == .streaming
                    || options.finalResultDeliveryMode == .insert
                    || options.simulateKeypresses
                let accessibilityGranted = requestAccessibilityPermission(
                    promptIfNeeded: false)
                publishPermissionInteractionFinished()
                publishDebug(
                    "permissions.accessibility granted=\(accessibilityGranted) requiresDirectInsertion=\(requiresDirectInsertion)"
                )
                accessibilityPermissionGranted = accessibilityGranted

                let modelRequiresOfflineTranscription =
                    options.selectedVoiceProviderID == VoiceProviderID.nvidiaParakeet.rawValue
                let requestedMode: DictationMode = modelRequiresOfflineTranscription
                    ? .finalize : options.mode
                let effectiveMode: DictationMode = accessibilityGranted ? requestedMode : .finalize
                if let sessionID = self.sessionState.snapshot().sessionID {
                    let mode: SessionMode = effectiveMode == .streaming
                        ? .streamingInsert : .finalizeInsert
                    _ = handleSessionEvent(.modeResolved(sessionID: sessionID, mode: mode))
                }
                try await configureEngine(for: options, runtimeMode: effectiveMode)
                guard !Task.isCancelled else { return }

                if accessibilityGranted {
                    var lockedTarget = try? captureFocusedTextTarget()
                    if lockedTarget == nil {
                        lockedTarget = resolveAvailableTextTarget()
                    }
                    withSessionLock {
                        self.target = lockedTarget
                        let sessionSnapshot = self.sessionState.snapshot()
                        if let sessionID = sessionSnapshot.sessionID {
                            let bindingID = lockedTarget == nil
                                ? nil : (sessionSnapshot.targetBindingID ?? UUID())
                            _ = self.sessionState.handle(
                                .targetAvailabilityChanged(
                                    sessionID: sessionID, bindingID: bindingID))
                        }
                        if lockedTarget != nil {
                            self.waitingForInsertionTarget = false
                        } else {
                            self.waitingForInsertionTarget = true
                        }
                    }
                    if lockedTarget == nil {
                        publishDiagnostic(
                            "Kein Textfeld aktiv. Das Diktat startet trotzdem und wartet auf ein fokussiertes Ziel."
                        )
                        schedulePendingStreamingInsertionIfNeeded()
                    }
                } else {
                    withSessionLock {
                        self.target = nil
                        if let sessionID = self.sessionState.snapshot().sessionID {
                            _ = self.sessionState.handle(
                                .targetAvailabilityChanged(sessionID: sessionID, bindingID: nil))
                        }
                        self.waitingForInsertionTarget = false
                    }
                    if requiresDirectInsertion {
                        publishDiagnostic(
                            "Bedienungshilfen fehlen. Das Diktat läuft im eingeschränkten Modus ohne direktes Einfügen."
                        )
                    }
                }
                withSessionLock {
                    self.runningLocale = options.language.locale
                    self.currentOptions = options
                    self.pausedMediaAppIdentifiers.removeAll()
                    self.latestInsertedPreview = ""
                    self.speechActivityDetected = false
                    self.speechChunkStreak = 0
                    self.maxObservedRMS = 0
                    self.maxObservedPeak = 0
                    self.audioPreprocessor.reset()
                    self.stableCommitter = self.makeStreamingCommitStabilizer(
                        for: options, runtimeMode: effectiveMode)
                    self.snippetMatcher = DefaultSnippetMatcher(rules: options.snippetRules)
                }

                try Task.checkCancellation()
                try beginDurableJob(options: options, runtimeMode: effectiveMode)
                try Task.checkCancellation()
                try speechRecognitionEngine.startStreamingForFileTranscription()
                try Task.checkCancellation()
                processQueue.sync { self.audioJournalBuffer.removeAll(keepingCapacity: true) }
                if options.muteMusicWhileDictating {
                    pauseMediaPlaybackBestEffort()
                }
                try startAudioCapture()
                try Task.checkCancellation()
                publishDebug(
                    "dictation.start.ready effectiveMode=\(effectiveMode == .streaming ? "streaming" : "finalize")"
                )

                withSessionLock {
                    if let sessionID = self.sessionState.snapshot().sessionID {
                        _ = self.sessionState.handle(
                            .recordingStarted(sessionID: sessionID))
                    }
                }
                publishSessionActivity(true)
                publishStatus("Recording")
                playSoundFeedback(.started, settings: options.soundFeedback)
                let modeText = effectiveMode == .streaming ? "Streaming Insert" : "Finalize Insert"
                let translationText =
                    options.translationOutput == .english ? ", translated to English" : ""
                publishDiagnostic(
                    "Recording (\(modeText), \(options.language.displayName)\(translationText))")
            } catch is CancellationError {
                stopAudioCapture()
                do {
                    try updateDurableState(
                        jobState: .interrupted,
                        attemptState: .interrupted,
                        failureMessage: nil)
                } catch {
                    publishDiagnostic("Abbruchstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
                }
                cleanupSession()
                finishJournalAndClearSession()
                return
            } catch {
                abortSession(reason: "Start failed: \(error.localizedDescription)")
            }
        }
    }

    func stop() async {
        let sessionSnapshot = sessionState.snapshot()
        guard isRunning(state: sessionSnapshot.state), let sessionID = sessionSnapshot.sessionID else {
            publishDiagnostic(DictationRuntimeError.notRunning.localizedDescription)
            return
        }

        do {
            publishDebug("dictation.stop.begin")
            guard handleSessionEvent(.stopRequested(sessionID: sessionID)) == .applied else { return }
            stopAudioCapture()
            try await finishAudioJournal()
            try ensureSessionActive(sessionID)
            try updateDurableState(
                jobState: .processing,
                attemptState: .running,
                checkpointStage: "audio-ready",
                failureMessage: nil)
            let final = try await transcribeFinalizedAudioJournal()
            try ensureSessionActive(sessionID)
            insertionQueue.sync {}
            await waitForLiveInsertionTasks()
            try ensureSessionActive(sessionID)
            let detectedLanguageCode = resolvedLanguageCode(from: final)
            let effectiveLocale = locale(for: detectedLanguageCode) ?? runningLocale
            let normalized = textProcessor.sanitize(
                textProcessor.normalize(final.text), stage: .final)
            let snippetAdjustedText = applySnippetsToFinalText(normalized, locale: effectiveLocale)
            let processingService = withSessionLock { aiProcessingService }
            let finalProcessingOutcome: AIProcessingOutcome
            if shouldRunFinalAIProcessing() {
                finalProcessingOutcome = await processingService.process(
                    AIProcessingRequest(
                        text: snippetAdjustedText,
                        stage: .final,
                        locale: effectiveLocale,
                        configuration: currentAIProcessingConfiguration(),
                        appContextText: withSessionLock { currentOptions?.finalContextText },
                        dictionaryTerms: withSessionLock { currentOptions?.dictionaryTerms ?? [] }
                    )
                )
            } else {
                finalProcessingOutcome = .bypassed(
                    text: snippetAdjustedText,
                    reason: "Final AI processing is skipped while live insertion is active."
                )
            }
            try ensureSessionActive(sessionID)
            let finalText = textProcessor.sanitize(
                finalProcessingOutcome.text, stage: .final)
            if let sessionID = withSessionLock({ sessionState.snapshot().sessionID }) {
                _ = handleSessionEvent(.finalSegment(sessionID: sessionID, text: finalText))
            }

            if shouldDiscardTranscript(finalText) {
                try discardDurableJob()
                publishTranscript("")
                publishStatus("Idle")
                publishDiagnostic(
                    "Kein verwertbares Sprachsignal erkannt. Das Transkript wurde verworfen.")
                playSoundFeedback(
                    .stopped, settings: withSessionLock { currentOptions?.soundFeedback })
                finishSessionDelivery(.historyOnlyNoTarget)
                cleanupSession()
                return
            }

            try ensureSessionActive(sessionID)
            let durableJobID = try persistFinalResult(finalText)
            let deliveryOutcome = await deliverFinalText(finalText)
            try ensureSessionActive(sessionID)
            finishSessionDelivery(deliveryOutcome)

            publishTranscript(finalText)
            emitProcessingDiagnosticIfNeeded(finalProcessingOutcome, stage: .final)
            let finalEventMetadata = withSessionLock {
                (
                    languageCode: detectedLanguageCode,
                    mode: currentOptions?.mode ?? .finalize
                )
            }
            publishFinalTranscript(
                FinalTranscriptEvent(
                    text: finalText,
                    languageCode: finalEventMetadata.languageCode,
                    mode: finalEventMetadata.mode,
                    deliveryOutcome: deliveryOutcome,
                    jobID: durableJobID
                )
            )
            publishStatus("Idle")
            publishDiagnostic("Letztes Transkript verarbeitet.")
            playSoundFeedback(.stopped, settings: withSessionLock { currentOptions?.soundFeedback })
            publishDebug(
                "dictation.stop.completed textLength=\(finalText.count) delivery=\(String(describing: deliveryOutcome))"
            )
        } catch {
            guard withSessionLock({ sessionState.snapshot().sessionID == sessionID }) else { return }
            if error is CancellationError {
                do {
                    try updateDurableState(
                        jobState: .interrupted,
                        attemptState: .interrupted,
                        failureMessage: nil)
                } catch {
                    publishDiagnostic("Abbruchstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
                }
                cleanupSession()
                finishJournalAndClearSession()
                return
            }
            if let sessionID = withSessionLock({ sessionState.snapshot().sessionID }) {
                _ = handleSessionEvent(
                    .sessionFailed(sessionID: sessionID, reason: error.localizedDescription))
            }
            do {
                try updateDurableState(
                    jobState: .failed,
                    attemptState: .failed,
                    failureMessage: error.localizedDescription)
            } catch {
                publishDiagnostic("Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
            }
            if recoverTranscriptAfterStopFailure(error) {
                cleanupSession()
                finishJournalAndClearSession()
                return
            }
            abortSession(reason: "Stop failed: \(error.localizedDescription)")
            return
        }

        cleanupSession()
    }

    private func ensureSessionActive(_ sessionID: UUID) throws {
        let isActive = withSessionLock {
            let snapshot = sessionState.snapshot()
            return snapshot.sessionID == sessionID && snapshot.state != .cancelled
        }
        guard isActive else { throw CancellationError() }
    }

    func openMicrophoneSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            )
        else { return }
        NSWorkspace.shared.open(url)
    }

    func openAccessibilitySettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Systemdialog für Bedienungshilfen anzeigen (ohne eine Diktatsitzung zu starten).
    func promptAccessibilityTrustFromUser() {
        _ = requestAccessibilityPermission(promptIfNeeded: true)
    }

    func setAIProcessingService(_ service: AIProcessingService) {
        withSessionLock {
            aiProcessingService = service
        }
    }

    private func handlePartialText(_ partial: PartialTranscript) {
        let sessionSnapshot = sessionState.snapshot()
        guard isRunning(state: sessionSnapshot.state),
              runningMode(sessionSnapshot.mode) == .streaming,
              let sessionID = sessionSnapshot.sessionID
        else { return }
        guard handleSessionEvent(.partialSegment(sessionID: sessionID, text: partial.text)) == .applied else {
            return
        }
        let runtimeSnapshot = withSessionLock { () -> (
            generation: UInt64,
            speechActivityDetected: Bool,
            hasLockedTarget: Bool
        )? in
            let current = sessionState.snapshot()
            guard current.sessionID == sessionID,
                  isRunning(state: current.state),
                  runningMode(current.mode) == .streaming
            else { return nil }
            return (
                generation: liveInsertionGeneration,
                speechActivityDetected: speechActivityDetected,
                hasLockedTarget: target != nil)
        }
        guard let runtimeSnapshot else { return }
        // Ohne gesichertes Textziel: RMS-Gate, sonst „Warten auf Ziel“ nur durch echten Sprachbeginn auslösen.
        // Mit Ziel: Partials sofort einfügen (sonst wirken leise Anfänge/Fernfeld-Mikros hackelig oder leer).
        if !runtimeSnapshot.hasLockedTarget {
            guard runtimeSnapshot.speechActivityDetected else { return }
        }

        let normalized = textProcessor.sanitize(
            textProcessor.normalize(partial.text), stage: .live)
        guard !normalized.isEmpty else { return }

        insertionQueue.async { [weak self] in
            guard let self else { return }
            let request = self.withSessionLock { () -> LiveInsertionRequest? in
                let current = self.sessionState.snapshot()
                guard current.sessionID == sessionID,
                      self.liveInsertionGeneration == runtimeSnapshot.generation,
                      self.isRunning(state: current.state),
                      self.runningMode(current.mode) == .streaming
                else { return nil }

                let stable = self.stableCommitter.ingestPartial(normalized)
                guard self.sessionState.handle(
                    .stableCommit(
                        sessionID: sessionID,
                        committedPrefix: stable.committedPrefix,
                        tail: stable.tail)) == .applied
                else { return nil }

                let committedWithSnippets = self.applySnippetsToFinalText(
                    stable.committedPrefix, locale: self.runningLocale)
                let mergedPatchText = self.textProcessor.sanitize(
                    self.textProcessor.normalize(committedWithSnippets + stable.tail),
                    stage: .live)
                let version = LiveInsertionVersion(
                    generation: runtimeSnapshot.generation,
                    sequence: UInt64(max(partial.sequenceNumber, 0)))
                if self.latestLiveInsertionVersion.map({
                    $0.generation == runtimeSnapshot.generation && $0.sequence >= version.sequence
                }) != true {
                    self.latestLiveInsertionVersion = version
                }
                return LiveInsertionRequest(
                    generation: runtimeSnapshot.generation,
                    sequence: UInt64(max(partial.sequenceNumber, 0)),
                    text: mergedPatchText)
            }
            guard let request else { return }
            let previousSubmission = self.withSessionLock {
                self.liveInsertionSubmissionTask
            }
            let submission = Task { [weak self] in
                guard let self else { return }
                await previousSubmission?.value
                await self.liveCoordinator().submit(request)
            }
            self.withSessionLock { self.liveInsertionSubmissionTask = submission }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        if let microphonePermissionOperation {
            return await microphonePermissionOperation()
        }
        return await permissionService.requestMicrophonePermission()
    }

    private func requestAccessibilityPermission(promptIfNeeded: Bool) -> Bool {
        permissionService.requestAccessibilityPermission(promptIfNeeded: promptIfNeeded)
    }

    private func captureFocusedTextTarget() throws -> LockedTextTarget {
        try focusedTextTargetService.captureFocusedTextTarget()
    }

    private func refreshLockedTextTarget(_ target: LockedTextTarget) throws -> LockedTextTarget {
        try focusedTextTargetService.refreshLockedTextTarget(target)
    }

    private func resolveAvailableTextTarget() -> LockedTextTarget? {
        focusedTextTargetService.resolveAvailableTextTarget(
            currentTarget: target,
            captureFocusedTextTarget: { try self.captureFocusedTextTarget() },
            captureFocusedTargetForPasteFallback: {
                self.focusedTextTargetService.captureFocusedTargetForPasteFallback()
            },
            refreshLockedTextTarget: { try self.refreshLockedTextTarget($0) }
        )
    }

    private func waitForAvailableTextTarget(timeoutNanoseconds: UInt64) async -> LockedTextTarget? {
        await focusedTextTargetService.waitForAvailableTextTarget(
            timeoutNanoseconds: timeoutNanoseconds,
            pollNanoseconds: pendingInsertionPollNanoseconds,
            resolveAvailableTextTarget: { self.resolveAvailableTextTarget() }
        )
    }

    private func deliverFinalText(_ finalText: String) async -> FinalTranscriptDeliveryOutcome {
        let currentOptions = withSessionLock { self.currentOptions }
        let activeStreamingTarget = withSessionLock { self.target }
        return await finalTranscriptDeliveryService.deliverFinalText(
            finalText,
            currentOptions: currentOptions,
            activeStreamingTarget: activeStreamingTarget,
            isAccessibilityTrusted: { AccessibilityTrust.isClientProcessTrusted() },
            resolveAvailableTextTarget: {
                self.resolveAvailableTextTarget()
            },
            waitForAvailableTextTarget: { timeout in
                await self.waitForAvailableTextTarget(timeoutNanoseconds: timeout)
            },
            setWaitingForInsertionTarget: { value in
                self.withSessionLock {
                    self.waitingForInsertionTarget = value
                }
            },
            copyTranscriptToClipboard: { text in
                self.copyTranscriptToClipboard(text)
            },
            insertFinalText: { text, target, options, allowFallbackPaste in
                try self.insertFinalText(
                    text, into: target, options: options, allowFallbackPaste: allowFallbackPaste)
            },
            replaceLiveText: { text, target, options, allowFallbackPaste in
                try self.replaceLiveTextWithFinalResult(
                    text, in: target, options: options, allowFallbackPaste: allowFallbackPaste)
            },
            publishDiagnostic: { value in
                self.publishDiagnostic(value)
            },
            publishFinalDeliveryMetrics: { metrics in
                self.publishFinalDeliveryMetrics(metrics)
            },
            pendingInsertionTimeoutNanoseconds: pendingInsertionTimeoutNanoseconds
        )
    }

    private func publishFinalDeliveryMetrics(_ metrics: FinalInsertionMetrics) {
        publishDebug(
            "dictation.final_delivery path=\(metrics.path) clipboardRestored=\(metrics.clipboardRestored) autoSent=\(metrics.autoSent)"
        )
    }

    private func schedulePendingStreamingInsertionIfNeeded() {
        let shouldSchedule = withSessionLock { () -> Bool in
            let session = sessionState.snapshot()
            guard pendingStreamingInsertionTask == nil,
                  runningMode(session.mode) == .streaming
            else {
                return false
            }
            return true
        }
        guard shouldSchedule else { return }

        let task = Task { [weak self] in
            defer {
                self?.withSessionLock {
                    self?.pendingStreamingInsertionTask = nil
                }
            }

            while let self {
                let loopSnapshot = self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    return (
                        sessionID: session.sessionID,
                        isRunning: self.isRunning(state: session.state),
                        waitingForInsertionTarget: self.waitingForInsertionTarget,
                        runningMode: self.runningMode(session.mode)
                    )
                }
                guard loopSnapshot.isRunning,
                    loopSnapshot.waitingForInsertionTarget,
                    loopSnapshot.runningMode == .streaming
                else {
                    break
                }
                try? await Task.sleep(nanoseconds: pendingInsertionPollNanoseconds)

                self.insertionQueue.async { [weak self] in
                    guard let self else { return }
                    let insertionSnapshot = self.withSessionLock {
                        let session = self.sessionState.snapshot()
                        return (
                            sessionID: session.sessionID,
                            isRunning: self.isRunning(state: session.state),
                            waitingForInsertionTarget: self.waitingForInsertionTarget,
                            latestInsertedPreview: self.latestInsertedPreview
                        )
                    }
                    guard insertionSnapshot.isRunning,
                          insertionSnapshot.waitingForInsertionTarget,
                          insertionSnapshot.sessionID == loopSnapshot.sessionID
                    else { return }
                    guard !insertionSnapshot.latestInsertedPreview.isEmpty else { return }
                    guard let resolvedTarget = self.resolveAvailableTextTarget() else { return }

                    do {
                        var activeTarget = resolvedTarget
                        // Wie `deliverFinalText`: Cmd+V-Fallback für Ziele, die kein zuverlässiges AX-Set liefern
                        _ = try self.replaceInsertedText(
                            insertionSnapshot.latestInsertedPreview, in: activeTarget,
                            allowFallbackPaste: true)
                        activeTarget.insertedLength = insertionSnapshot.latestInsertedPreview.count
                        self.withSessionLock {
                            self.target = activeTarget
                            self.waitingForInsertionTarget = false
                        }
                        self.updateTargetAvailability(activeTarget)
                        self.publishDiagnostic(
                            "Textziel erkannt. Der aktuelle Streaming-Text wird jetzt eingefügt.")
                    } catch {
                        // Keep waiting; the target may have changed again.
                    }
                }
            }
        }
        withSessionLock {
            pendingStreamingInsertionTask = task
        }
    }

    private func startAudioCapture() throws {
        guard let sessionID = sessionState.snapshot().sessionID else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let input = audioEngine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)

        guard
            let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
            )
        else {
            throw DictationRuntimeError.invalidAudioPipeline
        }

        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        guard converter != nil else {
            throw DictationRuntimeError.invalidAudioPipeline
        }

        let bufferGate = AudioCaptureBufferGate(maximumFrames: max(1024, Int(inputFormat.sampleRate * 2)))
        withSessionLock { captureBufferGate = bufferGate }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            switch bufferGate.reserve(frames: frames) {
            case .closed:
                return
            case .overflow:
                Task { [weak self] in
                    self?.abortSession(reason: "Audioverarbeitung überlastet; das gesicherte Diktat bleibt zur Wiederherstellung erhalten.",
                                       requiredActiveSession: sessionID)
                }
                return
            case .accepted:
                break
            }
            defer { bufferGate.submissionFinished() }
            let ownedBuffer: AVAudioPCMBuffer
            do {
                ownedBuffer = try copyCapturedAudio(buffer)
            } catch {
                bufferGate.release(frames: frames)
                if bufferGate.close() {
                    Task { [weak self] in
                        self?.abortSession(reason: error.localizedDescription, requiredActiveSession: sessionID)
                    }
                }
                return
            }
            self.processQueue.async { [weak self] in
                defer { bufferGate.release(frames: frames) }
                guard let self, self.sessionState.snapshot().sessionID == sessionID else { return }
                self.handleAudioBuffer(
                    ownedBuffer, inputFormat: inputFormat, targetFormat: targetFormat)
            }
        }

        audioEngine.prepare()
        try audioEngine.start()
        publishDebug(
            "audio.capture.started inputRate=\(Int(inputFormat.sampleRate)) targetRate=\(Int(targetFormat.sampleRate))"
        )
    }

    private func stopAudioCapture() {
        let bufferGate = withSessionLock { captureBufferGate }
        bufferGate?.closeAndWaitForSubmissions()
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        publishDebug("audio.capture.stopped")
    }

    private func handleAudioBuffer(
        _ buffer: AVAudioPCMBuffer, inputFormat: AVAudioFormat, targetFormat: AVAudioFormat
    ) {
        let sessionSnapshot = sessionState.snapshot()
        let isCurrentlyRunning = isRunning(state: sessionSnapshot.state)
        guard let converter else { return }

        let converted: AVAudioPCMBuffer
        do {
            converted = try convertCapturedAudio(
                buffer, inputFormat: inputFormat, targetFormat: targetFormat, converter: converter)
        } catch {
            if let sessionID = sessionSnapshot.sessionID {
                abortSession(reason: error.localizedDescription, requiredActiveSession: sessionID)
            }
            return
        }

        guard converted.frameLength > 0 else { return }
        guard let channelData = converted.floatChannelData?.pointee else {
            if let sessionID = sessionSnapshot.sessionID {
                abortSession(reason: DictationRuntimeError.audioBufferUnavailable.localizedDescription,
                             requiredActiveSession: sessionID)
            }
            return
        }

        let frameCount = Int(converted.frameLength)
        let audioSamples = Array(UnsafeBufferPointer(start: channelData, count: frameCount))
        if withSessionLock({ audioJournalWriter != nil }) {
            do {
                try appendToAudioJournal(audioSamples)
            } catch {
                abortSession(reason: "Audio journal could not accept captured audio: \(error.localizedDescription)")
                return
            }
        }
        guard isCurrentlyRunning else { return }

        updateSpeechActivityState(channelData: channelData, frameCount: frameCount)
        let audioConfiguration = withSessionLock {
            currentOptions?.audioProcessing ?? AudioProcessingConfiguration()
        }
        guard
            let processed = audioPreprocessor.process(
                audioSamples, configuration: audioConfiguration)
        else {
            return
        }
        guard !processed.wasSilenceSuppressed else {
            return
        }
        do {
            if let sessionID = withSessionLock({ sessionState.snapshot().sessionID }) {
                _ = handleSessionEvent(.audioChunk(sessionID: sessionID))
            }
            try speechRecognitionEngine.pushAudioPCM16kMono(
                processed.samples, frameCount: processed.samples.count)
        } catch {
            if let sessionID = withSessionLock({ sessionState.snapshot().sessionID }) {
                _ = handleSessionEvent(
                    .audioInterrupted(sessionID: sessionID, reason: error.localizedDescription))
            }
            abortSession(reason: "Audio push failed: \(error.localizedDescription)")
        }
    }

    private func updateSpeechActivityState(channelData: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }

        var sumSquares: Float = 0
        var peak: Float = 0
        for index in 0..<frameCount {
            let sample = channelData[index]
            sumSquares += sample * sample
            peak = max(peak, abs(sample))
        }

        let rms = sqrt(sumSquares / Float(frameCount))
        withSessionLock {
            maxObservedRMS = max(maxObservedRMS, rms)
            maxObservedPeak = max(maxObservedPeak, peak)

            if rms >= speechRMSActivationThreshold || peak >= speechPeakActivationThreshold {
                speechChunkStreak += 1
                if speechChunkStreak >= speechActivationChunkCount {
                    speechActivityDetected = true
                }
            } else if rms < speechRMSReleaseThreshold && peak < speechPeakReleaseThreshold {
                speechChunkStreak = max(0, speechChunkStreak - 1)
            }
        }
    }

    private func handleRecoverableStreamingInsertionFailure(_ error: Error, patchText: String)
        -> Bool
    {
        guard isRecoverableStreamingInsertionError(error) else {
            return false
        }

        withSessionLock {
            target = nil
            waitingForInsertionTarget = true
            latestInsertedPreview = patchText
        }
        updateTargetAvailability(nil)
        publishTranscript(patchText)
        schedulePendingStreamingInsertionIfNeeded()
        emitRecoverableInsertionDiagnosticIfNeeded(error)
        return true
    }

    private func isRecoverableStreamingInsertionError(_ error: Error) -> Bool {
        guard let runtimeError = error as? DictationRuntimeError else {
            return false
        }

        switch runtimeError {
        case .focusedElementUnavailable, .unsupportedTextTarget, .unsafePasteFallback:
            return true
        default:
            return false
        }
    }

    private func emitRecoverableInsertionDiagnosticIfNeeded(_ error: Error) {
        let now = Date()
        if let lastRecoverableInsertDiagnosticAt,
            now.timeIntervalSince(lastRecoverableInsertDiagnosticAt) < 1.5
        {
            return
        }
        lastRecoverableInsertDiagnosticAt = now
        publishDiagnostic(
            "Streaming wartet auf ein geeignetes Textfeld. Der bisherige Text bleibt erhalten.")
    }

    private func shouldDiscardTranscript(_ text: String) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return true }

        let lowered = normalized.lowercased()
        let normalizedToken = lowered.replacingOccurrences(
            of: "[^a-zA-ZäöüÄÖÜß]", with: "", options: .regularExpression)
        let suspiciousTokens: Set<String> = ["musik", "music", "you", "thanks"]
        let placeholderTokens: Set<String> = [
            "blank audio",
            "blankaudio",
            "blank-audio",
            "no audio",
            "noaudio",
            "no speech",
            "nospeech",
            "silence",
            "stille",
        ]

        if placeholderTokens.contains(lowered) || placeholderTokens.contains(normalizedToken) {
            return true
        }

        let speechSnapshot = withSessionLock {
            (
                speechActivityDetected: speechActivityDetected,
                maxObservedRMS: maxObservedRMS,
                maxObservedPeak: maxObservedPeak
            )
        }
        if !speechSnapshot.speechActivityDetected
            || (
                speechSnapshot.maxObservedRMS < speechRMSActivationThreshold
                    && speechSnapshot.maxObservedPeak < speechPeakActivationThreshold
            )
        {
            if normalized.count <= 24 {
                return true
            }
            if suspiciousTokens.contains(normalizedToken) {
                return true
            }
        }

        return false
    }

    private func replaceInsertedText(
        _ text: String,
        in lockedTarget: LockedTextTarget,
        allowFallbackPaste: Bool,
        preservingPrefixLength: Int = 0
    ) throws -> (path: String, clipboardRestored: Bool) {
        let restoreClipboardAfterPaste = withSessionLock {
            currentOptions?.restoreClipboardAfterPaste ?? true
        }
        return try streamingTextInsertionService.replaceInsertedText(
            text,
            in: lockedTarget,
            allowFallbackPaste: allowFallbackPaste,
            preservingPrefixLength: preservingPrefixLength,
            restoreClipboardAfterPaste: restoreClipboardAfterPaste
        ) { updatedTarget in
            self.withSessionLock {
                self.target = updatedTarget
            }
        }
    }

    private func streamingPreservedPrefixLength(
        previousText: String, newText: String, maximumMutableCharacterCount: Int
    ) -> Int {
        guard !previousText.isEmpty, !newText.isEmpty else { return 0 }

        let commonPrefixLength = previousText.commonPrefixLength(with: newText)
        let hardFloor = max(0, previousText.count - max(0, maximumMutableCharacterCount))
        return min(newText.count, max(commonPrefixLength, hardFloor))
    }

    private func pasteIntoFallbackTarget(_ target: LockedTextTarget, text: String) throws -> Bool {
        try streamingTextInsertionService.pasteIntoFallbackTarget(
            target,
            text: text,
            restoreClipboard: withSessionLock { currentOptions?.restoreClipboardAfterPaste ?? true }
        )
    }

    private func pasteIntoFallbackTarget(
        _ target: LockedTextTarget, text: String, restoreClipboard: Bool
    ) throws -> Bool {
        try streamingTextInsertionService.pasteIntoFallbackTarget(
            target,
            text: text,
            restoreClipboard: restoreClipboard
        )
    }

    private func insertFinalText(
        _ text: String,
        into lockedTarget: LockedTextTarget,
        options: DictationStartOptions,
        allowFallbackPaste: Bool
    ) throws -> FinalInsertionMetrics {
        try streamingTextInsertionService.insertFinalText(
            text,
            into: lockedTarget,
            options: options,
            allowFallbackPaste: allowFallbackPaste,
            onTargetUpdated: { updatedTarget in
                self.withSessionLock {
                    self.target = updatedTarget
                }
            }
        )
    }

    private func replaceLiveTextWithFinalResult(
        _ text: String,
        in lockedTarget: LockedTextTarget,
        options: DictationStartOptions,
        allowFallbackPaste: Bool
    ) throws -> FinalInsertionMetrics {
        let insertion = try replaceInsertedText(
            text,
            in: lockedTarget,
            allowFallbackPaste: allowFallbackPaste
        )
        var autoSent = false
        if options.autoSendAfterPaste {
            try sendReturnKey()
            autoSent = true
        }
        return FinalInsertionMetrics(
            path: insertion.path,
            clipboardRestored: insertion.clipboardRestored,
            autoSent: autoSent
        )
    }

    private func simulateKeyboardInsertion(_ text: String, into target: LockedTextTarget) throws {
        try streamingTextInsertionService.simulateKeyboardInsertion(text, into: target)
    }

    private func sendReturnKey() throws {
        try streamingTextInsertionService.sendReturnKey()
    }

    private func copyTranscriptToClipboard(_ text: String) {
        streamingTextInsertionService.copyTranscriptToClipboard(text)
    }

    private func configureEngine(for options: DictationStartOptions, runtimeMode: DictationMode)
        async throws
    {
        let pendingPreparation = withSessionLock { runtimePreparationTask }
        await pendingPreparation?.value
        try Task.checkCancellation()

        if let selectedDescriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true
        ), try SpeechRecognitionEngineFactory.backend(for: selectedDescriptor) == .fluidAudio {
            try await configureFluidEngine(options: options, runtimeMode: runtimeMode)
            return
        }
        let runtime = try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
            bundle: .main, appName: "WisprLocal")
        let preset = selectEnginePreset(options: options, runtimeMode: runtimeMode)
        let modelDescriptor = selectedVoiceModelDescriptor(for: options, runtime: runtime)
        let modelFile = modelDescriptor.localFileName ?? runtime.defaultModelFileName
        let modelURL: URL
        let backend = try SpeechRecognitionEngineFactory.backend(for: modelDescriptor)
        if backend == .nemoSpeech {
            modelURL = try VoiceModelInstaller.parakeetModelURL(fileName: modelFile)
        } else if backend == .fluidAudio {
            modelURL = try VoiceModelInstaller.nativeModelURL(modelID: modelDescriptor.id)
        } else {
            modelURL = runtime.modelsDirectoryURL.appendingPathComponent(modelFile)
        }

        let latencyProfile = selectLatencyProfile(
            options: options, preset: preset, runtimeMode: runtimeMode)
        let translationMode: ASRTranslationMode =
            modelDescriptor.supportsTranslationToEnglish
            ? options.translationOutput.asrTranslationMode
            : .original
        let config = ASRConfig(
            languageHint: options.language.asrHint,
            initialPrompt: options.asrInitialPrompt,
            translationMode: translationMode,
            modelID: modelFile,
            backend: backend,
            maximumRecordingDurationSeconds: modelDescriptor.maximumRecordingDurationSeconds,
            latencyProfile: latencyProfile,
            threadCount: preset.threadCount,
            beamSize: preset.beamSize,
            chunkMilliseconds: preset.chunkMilliseconds
        )

        if loadedModelPath == modelURL, loadedConfig == config {
            publishDebug("engine.configure.reuse model=\(modelURL.lastPathComponent)")
            return
        }

        if loadedConfig?.backend != nil, loadedConfig?.backend != config.backend {
            speechRecognitionEngine.releaseResources()
            speechRecognitionEngine = SpeechRecognitionEngineFactory.make(for: config.backend)
            bindEngineCallbacks()
        }
        try await speechRecognitionEngine.prepare(modelAt: modelURL, config: config)
        loadedModelPath = modelURL
        loadedConfig = config
        withSessionLock { runtimePrepared = true }
        publishDebug(
            "engine.configure.loaded model=\(modelURL.lastPathComponent) latency=\(config.latencyProfile.rawValue) threads=\(config.threadCount) beam=\(config.beamSize) chunkMs=\(config.chunkMilliseconds)"
        )
    }

    private func bindEngineCallbacks() {
        speechRecognitionEngine.onPartial = { [weak self] partial in self?.handlePartialText(partial) }
        speechRecognitionEngine.onFailure = { [weak self] error in
            guard let self,
                  let sessionID = self.sessionState.snapshot().sessionID
            else { return }
            self.abortSession(
                reason: "Live transcription failed: \(error.localizedDescription)",
                requiredActiveSession: sessionID)
        }
        speechRecognitionEngine.onDiagnostic = { [weak self] diagnostic in
            self?.publishDebug(diagnostic)
        }
    }

    func releaseModelBeforeRemoval(modelID: String) throws {
        guard !withSessionLock({ runtimePreparationGeneration != nil }) else {
            throw ASREngineError.backendUnavailable(
                "Wait for speech model preparation to finish before removing it.")
        }
        guard loadedConfig?.modelID == modelID else { return }
        let session = sessionState.snapshot()
        guard !isRunning(state: session.state), !isStarting(state: session.state) else {
            throw ASREngineError.backendUnavailable("Stop dictation before removing the active model.")
        }
        cancelRuntimeUnloadTask()
        speechRecognitionEngine.releaseResources()
        speechRecognitionEngine = SpeechRecognitionEngineFactory.make(
            for: loadedConfig?.backend ?? .whisperCpp)
        bindEngineCallbacks()
        loadedModelPath = nil
        loadedConfig = nil
        runtimePrepared = false
    }

    private func configureFluidEngine(options: DictationStartOptions, runtimeMode: DictationMode) async throws {
        guard let descriptor = LocalVoiceModelCatalog.model(id: options.selectedVoiceModelID, includeParakeet: true),
              descriptor.localFileName != nil,
              try SpeechRecognitionEngineFactory.backend(for: descriptor) == .fluidAudio
        else { throw ASREngineError.modelNotLoaded }
        guard model(descriptor, supports: options.language) else {
            throw ASREngineError.backendUnavailable("Choose a supported language or explicitly select another installed model.")
        }
        let url = try VoiceModelInstaller.nativeModelURL(modelID: descriptor.id)
        let config = ASRConfig(languageHint: options.language.asrHint, initialPrompt: nil,
            translationMode: .original, modelID: descriptor.id, backend: .fluidAudio,
            latencyProfile: runtimeMode == .streaming ? .streaming : .quality)
        if loadedModelPath == url, loadedConfig == config { return }
        publishStatus("Preparing speech model")
        publishDiagnostic("Preparing speech model for the Neural Engine. The first preparation can take several minutes.")
        let engine = try SpeechRecognitionEngineFactory.make(for: descriptor)
        do {
            try await Task.detached {
                try await engine.prepare(modelAt: url, config: config)
            }.value
            try Task.checkCancellation()
        } catch {
            engine.releaseResources()
            throw error
        }
        speechRecognitionEngine.releaseResources()
        speechRecognitionEngine = engine
        bindEngineCallbacks()
        loadedModelPath = url
        loadedConfig = config
        withSessionLock { runtimePrepared = true }
    }

    private func selectEnginePreset(
        options: DictationStartOptions, runtimeMode: DictationMode
    ) -> EnginePreset {
        let profile = capabilityProfiler.profile()
        let override: QualityOverride
        switch options.performance {
        case .auto:
            override = .auto
        case .fast:
            override = .fast
        case .balanced:
            override = .balanced
        case .accurate:
            override = .accurate
        }

        if runtimeMode == .streaming {
            return capabilityProfiler.streamingPreset(for: profile, override: override)
        }
        return capabilityProfiler.qualityPreset(for: profile, override: override)
    }

    private func selectLatencyProfile(
        options: DictationStartOptions, preset: EnginePreset, runtimeMode: DictationMode
    ) -> LatencyProfile {
        guard runtimeMode == .streaming else {
            return .quality
        }

        switch options.performance {
        case .fast:
            return .streaming
        case .balanced, .accurate:
            return .quality
        case .auto:
            return preset.beamSize > 1 ? .quality : .streaming
        }
    }

    private func makeStreamingCommitStabilizer(
        for options: DictationStartOptions, runtimeMode: DictationMode
    ) -> StreamingCommitStabilizer {
        let rewriteScope: StreamingRewriteScope
        switch options.liveRewriteScope {
        case .currentSentence:
            rewriteScope = .currentSentence
        case .currentSentenceAndPreviousSentence:
            rewriteScope = .recentContext
        case .currentSentenceAndTwoPreviousSentences:
            rewriteScope = .wideContext
        case .currentParagraph:
            rewriteScope = .currentParagraph
        }

        switch options.performance {
        case .fast:
            return StreamingCommitStabilizer(
                stabilityThreshold: 2,
                minimumCommitExtensionLength: 1,
                rewriteScope: rewriteScope
            )
        case .balanced:
            return StreamingCommitStabilizer(
                stabilityThreshold: 3,
                minimumCommitExtensionLength: 4,
                rewriteScope: rewriteScope
            )
        case .accurate:
            return StreamingCommitStabilizer(
                stabilityThreshold: 3,
                minimumCommitExtensionLength: 6,
                rewriteScope: rewriteScope
            )
        case .auto:
            let preset = selectEnginePreset(options: options, runtimeMode: runtimeMode)
            if preset.beamSize > 1 {
                return StreamingCommitStabilizer(
                    stabilityThreshold: 3,
                    minimumCommitExtensionLength: 4,
                    rewriteScope: rewriteScope
                )
            }
            return StreamingCommitStabilizer(
                stabilityThreshold: 2,
                minimumCommitExtensionLength: 2,
                rewriteScope: rewriteScope
            )
        }
    }

    private func selectedVoiceModelDescriptor(
        for options: DictationStartOptions,
        runtime: InstalledWhisperRuntime
    ) -> VoiceModelDescriptor {
        let includeParakeet = true
        var availableModelFiles = Set(runtime.availableModelFileNames)
        if let parakeetModel = try? VoiceModelInstaller.parakeetModelURL(
            fileName: "parakeet-tdt-0.6b-v3.q8_0.gguf"),
            FileManager.default.fileExists(atPath: parakeetModel.path) {
            availableModelFiles.insert(parakeetModel.lastPathComponent)
        }
        let catalogModels = LocalVoiceModelCatalog.availableModels(includeParakeet: includeParakeet)
        let fallbackDescriptor =
            LocalVoiceModelCatalog.model(
                id: LocalVoiceModelCatalog.defaultModelID, includeParakeet: includeParakeet)
            ?? catalogModels.first
            ?? VoiceModelDescriptor(
                id: LocalVoiceModelCatalog.defaultModelID,
                providerID: VoiceProviderID.whisperCpp.rawValue,
                displayName: "Standard",
                languageCode: nil,
                languageScope: .all,
                supportsTranslationToEnglish: true,
                speedScore: 8,
                accuracyScore: 5,
                sizeLabel: LocalVoiceModelCatalog.formattedDownloadSize(
                    LocalVoiceModelCatalog.defaultModelExpectedBytes),
                installState: .requiredFirstRun,
                localFileName: runtime.defaultModelFileName,
                downloadIdentifier: "base"
            )

        let requestedDescriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID, includeParakeet: includeParakeet)
        guard var resolvedDescriptor = requestedDescriptor else {
            return fallbackDescriptor
        }

        if !model(resolvedDescriptor, supports: options.language) {
            let compatibleOverride = catalogModels.first {
                $0.providerID == resolvedDescriptor.providerID
                    && $0.id != resolvedDescriptor.id
                    && model($0, supports: options.language)
                    && modelFileExists($0, availableModelFiles: availableModelFiles)
            }
            resolvedDescriptor = compatibleOverride ?? fallbackDescriptor
        }

        if modelFileExists(resolvedDescriptor, availableModelFiles: availableModelFiles) {
            return resolvedDescriptor
        }

        if modelFileExists(fallbackDescriptor, availableModelFiles: availableModelFiles) {
            return fallbackDescriptor
        }

        if let installedCatalogDescriptor = catalogModels.first(where: {
            modelFileExists($0, availableModelFiles: availableModelFiles)
        }) {
            return installedCatalogDescriptor
        }

        return fallbackDescriptor
    }

    private func model(_ descriptor: VoiceModelDescriptor, supports language: DictationLanguage) -> Bool {
        if language == .auto { return descriptor.supportsAutomaticLanguageDetection }
        if descriptor.languageCode == language.rawValue { return true }
        guard descriptor.supportsLanguageSelection else { return false }
        if let fixedCode = descriptor.languageCode, fixedCode != language.rawValue { return false }
        return descriptor.supportedLanguageCodes?.contains(language.rawValue) ?? true
    }

    private func modelFileExists(
        _ descriptor: VoiceModelDescriptor, availableModelFiles: Set<String>
    ) -> Bool {
        guard let localFileName = descriptor.localFileName else {
            return false
        }
        return availableModelFiles.contains(localFileName)
    }

    private func applySnippetsToFinalText(_ text: String, locale: Locale) -> String {
        guard let snippetMatcher else { return text }
        return snippetMatcher.applyToFinal(text, locale: locale)
    }

    private func currentAIProcessingConfiguration() -> AIProcessingConfiguration {
        withSessionLock {
            currentOptions?.aiProcessing
                ?? AIProcessingConfiguration(enabled: false, selectedModelID: nil)
        }
    }

    private func playSoundFeedback(
        _ event: SoundFeedbackEvent, settings: SoundFeedbackConfiguration?
    ) {
        guard let settings, settings.enabled else { return }
        soundFeedbackPlayer.play(event: event, volume: settings.volume)
    }

    private func shouldRunFinalAIProcessing() -> Bool {
        withSessionLock {
            guard let currentOptions else { return false }
            return currentOptions.aiProcessing.applyToFinalResult
        }
    }

    private func processLiveTextIfNeeded(
        _ liveRequest: LiveInsertionRequest
    ) async -> LiveInsertionResult {
        guard isLiveInsertionGenerationCurrent(liveRequest.generation) else {
            return LiveInsertionResult(
                generation: liveRequest.generation,
                sequence: liveRequest.sequence,
                text: liveRequest.text)
        }
        if let cooldownUntil = withSessionLock({ liveAIProcessingCooldownUntil }),
            cooldownUntil > Date()
        {
            return LiveInsertionResult(
                generation: liveRequest.generation,
                sequence: liveRequest.sequence,
                text: liveRequest.text)
        }

        let aiRequest = AIProcessingRequest(
            text: liveRequest.text,
            stage: .live,
            locale: runningLocale,
            configuration: currentAIProcessingConfiguration(),
            appContextText: withSessionLock { currentOptions?.liveContextText },
            dictionaryTerms: withSessionLock { currentOptions?.dictionaryTerms ?? [] }
        )
        let processingService = withSessionLock { aiProcessingService }

        let outcome = await processingService.process(aiRequest)
        guard isLiveInsertionGenerationCurrent(liveRequest.generation) else {
            return LiveInsertionResult(
                generation: liveRequest.generation,
                sequence: liveRequest.sequence,
                text: liveRequest.text)
        }
        if case .failedFallback(_, _, let reason) = outcome,
            isTransientAILiveFailure(reason: reason)
        {
            withSessionLock {
                liveAIProcessingCooldownUntil = Date().addingTimeInterval(8)
            }
        }
        emitProcessingDiagnosticIfNeeded(outcome, stage: .live)
        return LiveInsertionResult(
            generation: liveRequest.generation,
            sequence: liveRequest.sequence,
            text: outcome.text)
    }

    private func enqueueLivePatchInsertion(_ result: LiveInsertionResult) async {
        await withCheckedContinuation { continuation in
            insertionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                let shouldInsert = self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    return self.liveInsertionGeneration == result.generation
                        && self.latestLiveInsertionVersion?.accepts(result) == true
                        && self.isRunning(state: session.state)
                        && self.runningMode(session.mode) == .streaming
                }
                guard shouldInsert else {
                    continuation.resume()
                    return
                }
                self.insertLivePatch(result.text)
                continuation.resume()
            }
        }
    }

    private func insertLivePatch(_ patchText: String) {
        var target = self.target
        guard !patchText.isEmpty else { return }

        if target == nil {
            if let resolvedTarget = resolveAvailableTextTarget() {
                target = resolvedTarget
            } else {
                withSessionLock {
                    waitingForInsertionTarget = true
                    latestInsertedPreview = patchText
                }
                publishTranscript(patchText)
                schedulePendingStreamingInsertionIfNeeded()
                return
            }
        }

        let maximumMutableCharacterCount = withSessionLock {
            currentOptions?.liveRewriteScope.maximumMutableCharacterCount ?? 72
        }
        let preservePrefixLength = self.target == nil
            ? 0
            : streamingPreservedPrefixLength(
                previousText: latestInsertedPreview,
                newText: patchText,
                maximumMutableCharacterCount: maximumMutableCharacterCount
            )

        if patchText == latestInsertedPreview, self.target != nil { return }

        do {
            guard var activeTarget = target else { return }
            _ = try replaceInsertedText(
                patchText,
                in: activeTarget,
                allowFallbackPaste: activeTarget.prefersKeyboardInsertion,
                preservingPrefixLength: preservePrefixLength
            )
            activeTarget.insertedLength = patchText.count
            withSessionLock {
                self.target = activeTarget
                waitingForInsertionTarget = false
                latestInsertedPreview = patchText
            }
            updateTargetAvailability(activeTarget)
            publishTranscript(patchText)
        } catch {
            withSessionLock { self.target = nil }
            updateTargetAvailability(nil)
            do {
                if let resolvedTarget = resolveAvailableTextTarget() {
                    var reboundTarget = resolvedTarget
                    _ = try replaceInsertedText(
                        patchText,
                        in: reboundTarget,
                        allowFallbackPaste: reboundTarget.prefersKeyboardInsertion,
                        preservingPrefixLength: preservePrefixLength
                    )
                    reboundTarget.insertedLength = patchText.count
                    withSessionLock {
                        self.target = reboundTarget
                        waitingForInsertionTarget = false
                        latestInsertedPreview = patchText
                    }
                    updateTargetAvailability(reboundTarget)
                    publishTranscript(patchText)
                } else {
                    withSessionLock {
                        waitingForInsertionTarget = true
                        latestInsertedPreview = patchText
                    }
                    publishTranscript(patchText)
                    schedulePendingStreamingInsertionIfNeeded()
                }
            } catch {
                if handleRecoverableStreamingInsertionFailure(error, patchText: patchText) { return }
                abortSession(reason: "Streaming insert failed: \(error.localizedDescription)")
            }
        }
    }

    private func waitForLiveInsertionTasks() async {
        let (generation, submission) = withSessionLock {
            (liveInsertionGeneration, liveInsertionSubmissionTask)
        }
        await submission?.value
        await liveCoordinator().waitUntilIdle(generation: generation)
    }

    private func isLiveInsertionGenerationCurrent(_ generation: UInt64) -> Bool {
        withSessionLock { liveInsertionGeneration == generation }
    }

    private func invalidateLiveInsertionTasks() {
        let generation = withSessionLock { () -> UInt64 in
            liveInsertionGeneration += 1
            latestLiveInsertionVersion = nil
            return liveInsertionGeneration
        }
        notifyLiveCoordinatorOfInvalidation(before: generation)
    }

    private func liveCoordinator() -> LiveInsertionCoordinator {
        withSessionLock { liveInsertionCoordinator }
    }

    private func notifyLiveCoordinatorOfInvalidation(before generation: UInt64) {
        let coordinator = liveCoordinator()
        Task { await coordinator.invalidate(before: generation) }
    }

    private func drainLiveInsertionQueue() {
        guard DispatchQueue.getSpecific(key: insertionQueueKey) != true else { return }
        insertionQueue.sync {}
    }

    private func emitProcessingDiagnosticIfNeeded(
        _ outcome: AIProcessingOutcome, stage: AIProcessingStage
    ) {
        switch outcome {
        case .processed where stage == .final:
            if let message = outcome.diagnosticMessage {
                publishDiagnostic(message)
            }
        case .failedFallback:
            if let message = outcome.diagnosticMessage {
                if stage == .live {
                    let shouldEmit = withSessionLock { () -> Bool in
                        let now = Date()
                        if let lastAt = lastLiveAIFailureDiagnosticAt,
                            now.timeIntervalSince(lastAt) < 12,
                            lastLiveAIFailureMessage == message
                        {
                            return false
                        }
                        lastLiveAIFailureDiagnosticAt = now
                        lastLiveAIFailureMessage = message
                        return true
                    }
                    guard shouldEmit else { return }
                }
                publishDiagnostic(message)
            }
        default:
            break
        }
    }

    private func resolvedLanguageCode(from final: FinalTranscript) -> String {
        let detectedLanguage = final.language?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if let detectedLanguage, !detectedLanguage.isEmpty {
            return detectedLanguage
        }

        return withSessionLock {
            currentOptions?.language.rawValue ?? "auto"
        }
    }

    private func locale(for languageCode: String) -> Locale? {
        switch languageCode {
        case "de":
            return Locale(identifier: "de_DE")
        case "en":
            return Locale(identifier: "en_US")
        default:
            return nil
        }
    }

    private func cleanupSession() {
        publishDebug("dictation.cleanup.begin")
        let tasksToCancel = withSessionLock { () -> (Task<Void, Never>?, Task<Void, Never>?, UInt64) in
            let startTask = self.startTask
            let pendingTask = self.pendingStreamingInsertionTask
            self.startTask = nil
            self.sessionState.reset()
            self.currentOptions = nil
            self.target = nil
            self.latestInsertedPreview = ""
            self.snippetMatcher = nil
            self.waitingForInsertionTarget = false
            self.liveAIProcessingCooldownUntil = nil
            self.lastLiveAIFailureDiagnosticAt = nil
            self.lastLiveAIFailureMessage = nil
            self.pendingStreamingInsertionTask = nil
            self.liveInsertionGeneration += 1
            self.latestLiveInsertionVersion = nil
            self.speechActivityDetected = false
            self.speechChunkStreak = 0
            self.maxObservedRMS = 0
            self.maxObservedPeak = 0
            self.lastRecoverableInsertDiagnosticAt = nil
            self.accessibilityPermissionGranted = false
            return (startTask, pendingTask, liveInsertionGeneration)
        }
        tasksToCancel.0?.cancel()
        tasksToCancel.1?.cancel()
        notifyLiveCoordinatorOfInvalidation(before: tasksToCancel.2)
        stopAudioCapture()
        audioEngine.reset()
        converter = nil
        audioPreprocessor.reset()
        speechRecognitionEngine.resetStreaming()
        resumeMediaPlaybackBestEffort()
        stableCommitter.reset()
        publishSessionActivity(false)
        scheduleRuntimeUnloadIfNeeded()
        withSessionLock { abortInProgress = false }
        publishDebug("dictation.cleanup.end")
    }

    private func isTransientAILiveFailure(reason: String) -> Bool {
        let lowered = reason.lowercased()
        return lowered.contains("verbindung zum server konnte nicht hergestellt werden")
            || lowered.contains("connection")
            || lowered.contains("timed out")
            || lowered.contains("timeout")
            || lowered.contains("network")
    }

    private func recoverTranscriptAfterStopFailure(_ error: Error) -> Bool {
        let recoverySnapshot = withSessionLock { () -> (mode: DictationMode?, text: String, languageCode: String) in
            let session = sessionState.snapshot()
            return (
                mode: runningMode(session.mode),
                text: latestInsertedPreview.trimmingCharacters(in: .whitespacesAndNewlines),
                languageCode: currentOptions?.language.rawValue ?? "auto"
            )
        }

        guard recoverySnapshot.mode == .streaming, !recoverySnapshot.text.isEmpty else {
            return false
        }

        var durableJobID: UUID?
        do {
            durableJobID = try persistFinalResult(recoverySnapshot.text)
        } catch {
            publishDiagnostic("Geretteter Text konnte nicht in SQLite gesichert werden: \(error.localizedDescription)")
            durableJobID = withSessionLock { activeJobID }
        }

        publishTranscript(recoverySnapshot.text)
        publishFinalTranscript(
            FinalTranscriptEvent(
                text: recoverySnapshot.text,
                languageCode: recoverySnapshot.languageCode,
                mode: .streaming,
                deliveryOutcome: .failed(error.localizedDescription),
                jobID: durableJobID
            )
        )
        publishStatus("Idle")
        publishDiagnostic(
            "ASR-Finalisierung fehlgeschlagen. Letzter stabiler Live-Text wurde in der History gesichert."
        )
        playSoundFeedback(.stopped, settings: withSessionLock { currentOptions?.soundFeedback })
        publishDebug(
            "dictation.stop.recovered_from_error reason=\(error.localizedDescription) chars=\(recoverySnapshot.text.count)"
        )
        return true
    }

    private func pauseMediaPlaybackBestEffort() {
        pauseMediaIfPlaying(appName: "Music", bundleIdentifier: "com.apple.Music")
        pauseMediaIfPlaying(appName: "Spotify", bundleIdentifier: "com.spotify.client")
    }

    private func resumeMediaPlaybackBestEffort() {
        let identifiers = pausedMediaAppIdentifiers
        guard !identifiers.isEmpty else { return }

        if identifiers.contains("com.apple.Music") {
            runAppleScriptBestEffort(
                """
                tell application "Music"
                    play
                end tell
                """
            )
        }

        if identifiers.contains("com.spotify.client") {
            runAppleScriptBestEffort(
                """
                tell application "Spotify"
                    play
                end tell
                """
            )
        }

        pausedMediaAppIdentifiers.removeAll()
    }

    private func pauseMediaIfPlaying(appName: String, bundleIdentifier: String) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .isEmpty
        else { return }

        let descriptor = runAppleScriptBestEffort(
            """
            tell application "\(appName)"
                if player state is playing then
                    pause
                    return "paused"
                end if
                return "noop"
            end tell
            """
        )

        if descriptor?.stringValue == "paused" {
            pausedMediaAppIdentifiers.insert(bundleIdentifier)
        }
    }

    @discardableResult
    private func runAppleScriptBestEffort(_ source: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else {
            return nil
        }

        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if let error, let message = error[NSAppleScript.errorMessage] as? String {
            publishDiagnostic("Media control skipped: \(message)")
        }
        return descriptor
    }

    private func scheduleRuntimeUnloadIfNeeded() {
        guard withSessionLock({ runtimePrepared }) else {
            cancelRuntimeUnloadTask()
            return
        }

        let timeout = withSessionLock { voiceModelActiveDuration.seconds }
        guard let timeout else {
            cancelRuntimeUnloadTask()
            return
        }

        cancelRuntimeUnloadTask()
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard let self else { return }
            guard !Task.isCancelled else { return }
            self.unloadPreparedRuntimeIfNeeded()
        }

        withSessionLock {
            runtimeUnloadTask = task
        }
        publishDebug("runtime.unload.scheduled after=\(Int(timeout))s")
    }

    private func cancelRuntimeUnloadTask() {
        let task = withSessionLock {
            let task = runtimeUnloadTask
            runtimeUnloadTask = nil
            return task
        }
        task?.cancel()
    }

    private func unloadPreparedRuntimeIfNeeded() {
        let shouldUnload = withSessionLock {
            guard runtimePrepared else { return false }
            let session = sessionState.snapshot()
            guard !isRunning(state: session.state), !isStarting(state: session.state) else { return false }
            runtimePrepared = false
            loadedModelPath = nil
            loadedConfig = nil
            return true
        }

        guard shouldUnload else {
            scheduleRuntimeUnloadIfNeeded()
            return
        }

        speechRecognitionEngine.releaseResources()
        speechRecognitionEngine = SpeechRecognitionEngineFactory.make(for: .whisperCpp)
        bindEngineCallbacks()
        publishDiagnostic(
            "ASR runtime war im Leerlauf zu lange inaktiv und wird beim nächsten Start neu geladen."
        )
        publishDebug("runtime.unload.completed")
    }

    private func abortSession(reason: String) {
        abortSession(reason: reason, requiredActiveSession: nil)
    }

    private func abortSession(reason: String, requiredActiveSession: UUID?) {
        let shouldAbort = withSessionLock { () -> Bool in
            guard !abortInProgress else { return false }
            let session = sessionState.snapshot()
            if let requiredActiveSession {
                guard session.sessionID == requiredActiveSession,
                      isStarting(state: session.state) || isRunning(state: session.state) else { return false }
            }
            guard isStarting(state: session.state) || isRunning(state: session.state)
                || activeJobID != nil || activeAttemptID != nil
                || audioJournalWriter != nil
            else { return false }
            abortInProgress = true
            return true
        }
        guard shouldAbort else { return }
        invalidateLiveInsertionTasks()
        drainLiveInsertionQueue()
        let feedback = withSessionLock { currentOptions?.soundFeedback }
        if let sessionID = withSessionLock({ sessionState.snapshot().sessionID }) {
            _ = handleSessionEvent(.sessionFailed(sessionID: sessionID, reason: reason))
        }
        do {
            try updateDurableState(
                jobState: .failed,
                attemptState: .failed,
                failureMessage: reason)
        } catch {
            publishDiagnostic("Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        speechRecognitionEngine.cancelStreaming()
        cleanupSession()
        finishJournalAndClearSession()
        publishStatus("Error")
        publishDiagnostic(reason)
        playSoundFeedback(.failed, settings: feedback)
    }

    private func finishSessionDelivery(_ outcome: FinalTranscriptDeliveryOutcome) {
        guard let sessionID = withSessionLock({ sessionState.snapshot().sessionID }) else { return }
        let operationID = UUID()
        switch outcome {
        case .failed(let reason):
            _ = handleSessionEvent(
                .insertFailed(sessionID: sessionID, operationID: operationID, reason: reason))
        case .inserted, .copiedToClipboard, .historyOnlyNoTarget:
            _ = handleSessionEvent(.insertSucceeded(sessionID: sessionID, operationID: operationID))
        }
    }

    private func publishStatus(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(value)
        }
    }

    private func publishDiagnostic(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onDiagnostic?(value)
        }
    }

    private func publishDebug(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onDebugEvent?(value)
        }
    }

    private func publishTranscript(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onTranscript?(value)
        }
    }

    private func publishFinalTranscript(_ value: FinalTranscriptEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.onFinalTranscript?(value)
        }
    }

    private func publishSessionActivity(_ isActive: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.onSessionActivityChanged?(isActive)
        }
    }
}

extension String {
    fileprivate func commonPrefixLength(with other: String) -> Int {
        var lhsIndex = startIndex
        let rhs = other
        var rhsIndex = rhs.startIndex
        var length = 0

        while lhsIndex < endIndex,
            rhsIndex < rhs.endIndex,
            self[lhsIndex] == rhs[rhsIndex]
        {
            length += 1
            formIndex(after: &lhsIndex)
            rhs.formIndex(after: &rhsIndex)
        }

        return length
    }
}
