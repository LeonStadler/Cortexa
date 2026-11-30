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
    let canResumeTextProcessing: Bool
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

    private var speechRecognitionEngine: any SpeechRecognitionEngine =
        SpeechRecognitionEngineFactory.makeDefault()
    private var speechRecognitionEngineRuntime: VoiceModelRuntime = .whisperCpp
    private let processQueue = DispatchQueue(label: "wispr.dictation.process", qos: .userInitiated)
    private let insertionQueue = DispatchQueue(label: "wispr.dictation.insert", qos: .userInitiated)
    private let insertionQueueKey = DispatchSpecificKey<Bool>()
    private let capabilityProfiler = CapabilityProfiler()
    private lazy var speechRuntimeConfigurationResolver = SpeechRuntimeConfigurationResolver(
        capabilityProfiler: capabilityProfiler)
    private var aiProcessingService = AIProcessingService()
    private let soundFeedbackPlayer = SoundFeedbackPlayer()
    private let sessionLock = NSLock()
    private let permissionService = RuntimePermissionService()
    private let focusedTextTargetService = FocusedTextTargetService()
    private let streamingTextInsertionService = StreamingTextInsertionService()
    private let finalTranscriptDeliveryService = FinalTranscriptDeliveryService()
    private let durableJobCoordinator: DurableDictationJobCoordinator
    private let speechModelArtifactLocator = SpeechModelArtifactLocator()
    private var audioArtifactCleanupInProgress = false
    private let sessionCleanupGate = SessionCleanupGate()
    private var latestSessionStatusID: UUID?
    private var sessionStatusGeneration: UInt64 = 0
    private var terminalSessionStatusID: UUID?
    private var activeReprocessJobID: UUID? { reprocessingCoordinator.activeJobID }
    private var activeReprocessTask: Task<Void, Error>? { reprocessingCoordinator.activeTask }
    private var abortInProgress = false

    private var activeJobID: UUID? { durableJobCoordinator.activeJob?.jobID }
    private var activeAttemptID: UUID? { durableJobCoordinator.activeJob?.attemptID }

    private let audioCaptureService = AVAudioCaptureService()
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
    private var startTaskSessionID: UUID?
    private var runtimePrepared = false
    private var installedRuntime: InstalledWhisperRuntime?
    private var installedRuntimePreparationTask: Task<InstalledWhisperRuntime, Error>?
    private var installedRuntimePreparationGeneration: UUID?
    private var latestInsertedPreview = ""
    private var stableCommitter = StreamingCommitStabilizer(stabilityThreshold: 2)
    private let textProcessor = DictationTextProcessor()
    private lazy var reprocessingCoordinator = DictationReprocessingCoordinator(
        durableJobCoordinator: durableJobCoordinator,
        speechModelArtifactLocator: speechModelArtifactLocator,
        textProcessor: textProcessor,
        aiServiceProvider: { [weak self] in
            guard let self else { throw DictationRuntimeError.invalidAudioPipeline }
            return self.withSessionLock { self.aiProcessingService }
        },
        publishFinalTranscript: { [weak self] event in
            self?.publishFinalTranscript(event)
        },
        publishDiagnostic: { [weak self] message in
            self?.publishDiagnostic(message)
        },
        publishProcessingOutcome: { [weak self] outcome in
            self?.emitProcessingDiagnosticIfNeeded(outcome, stage: .final)
        },
        injectedOperation: reprocessingOperation,
        audioTranscriptionOperation: nil)
    private var snippetMatcher: DefaultSnippetMatcher?
    private var loadedModelPath: URL?
    private var loadedConfig: ASRConfig?
    private let asrCallbackBinding = ASRCallbackBinding()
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
        self.durableJobCoordinator = DurableDictationJobCoordinator(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(
                rootDirectory: storageRootDirectory),
            audioJournalDirectoryURL: AppShellStoragePaths.audioJournalDirectoryURL(
                rootDirectory: storageRootDirectory),
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: storageRootDirectory),
            processQueue: self.processQueue)
    }

    private func withSessionLock<T>(_ work: () throws -> T) rethrows -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return try work()
    }

    private func beginDurableJob(
        options: DictationStartOptions,
        runtimeMode: DictationMode,
        sessionID: UUID
    ) throws {
        guard withSessionLock({ sessionState.snapshot().sessionID == sessionID }) else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let configuration = try makeConfigurationSnapshot(options: options)
        let jobID = try withSessionLock {
            guard sessionState.snapshot().sessionID == sessionID,
                  !sessionCleanupGate.isActive,
                  !abortInProgress else { throw CancellationError() }
            return try durableJobCoordinator.begin(
                configuration: configuration,
                runtimeMode: runtimeMode,
                sessionID: sessionID,
                onFailure: { [weak self] error, jobID, sessionID in
                    self?.handleAudioJournalFailure(error, jobID: jobID, sessionID: sessionID)
                })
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
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String? = nil,
        failureMessage: String?
    ) throws {
        try durableJobCoordinator.transition(
            sessionID: sessionID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage)
    }

    private func persistFinalResult(_ transcript: String, sessionID: UUID) throws -> UUID? {
        try durableJobCoordinator.persistFinalResult(transcript, sessionID: sessionID) { [weak self] error in
            self?.publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    private func persistASRCheckpoint(
        transcript: String,
        recognizedLanguageCode: String?,
        sessionID: UUID
    ) throws {
        try durableJobCoordinator.persistASRCheckpoint(
            sessionID: sessionID,
            transcript: transcript,
            recognizedLanguageCode: recognizedLanguageCode)
    }

    func deleteHistoryJob(id: UUID) throws {
        try durableJobCoordinator.deleteHistoryJob(
            id: id,
            activeReprocessJobID: withSessionLock { activeReprocessJobID })
    }

    func cleanupPendingJobDeletions() throws -> [UUID] {
        try durableJobCoordinator.cleanupPendingJobDeletions()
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
        return try durableJobCoordinator.cleanupOrphanedAudioArtifacts()
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try durableJobCoordinator.markOrphanedJobsInterrupted()
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        try durableJobCoordinator.loadRecoverableDictations()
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
            return reprocessingCoordinator.start(jobID: jobID)
        }
        guard let task else {
            throw JobPersistenceError.invalidData("Ein anderes Diktat oder eine Wiederverarbeitung läuft bereits.")
        }
        try await reprocessingCoordinator.waitForCompletion(of: task)
    }

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] {
        try durableJobCoordinator.loadCompletedHistoryEntries()
    }

    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int {
        try durableJobCoordinator.importLegacyHistoryEntries(entries)
    }

    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        durableJobCoordinator.setAudioRetentionPolicy(policy)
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
        try durableJobCoordinator.cleanupCompletedAudioJournals(policy: policy, now: now)
    }

    private func discardDurableJob(sessionID: UUID) throws {
        try durableJobCoordinator.discardActiveJob(sessionID: sessionID) { [weak self] error in
            self?.publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    private func handleAudioJournalFailure(
        _ error: PCMJournalWriterError, jobID: UUID, sessionID: UUID
    ) {
        publishDiagnostic("Audiojournal fehlgeschlagen: \(error.localizedDescription)")
        Task { [weak self] in
            self?.abortSession(
                reason: "Audiojournal fehlgeschlagen: \(error.localizedDescription)",
                requiredActiveSession: sessionID)
        }
    }

    private func flushAudioJournalBuffer() throws {
        try durableJobCoordinator.flushAudioJournalBuffer()
    }

    private func appendToAudioJournal(_ samples: [Float], sessionID: UUID) throws {
        try durableJobCoordinator.appendAudio(sessionID: sessionID, samples: samples)
    }

    private func finishAudioJournal() async throws {
        try await durableJobCoordinator.finishAudioJournal()
    }

    private func transcribeFinalizedAudioJournal() async throws -> FinalTranscript {
        guard let job = durableJobCoordinator.activeJob,
              let asrConfig = withSessionLock({ loadedConfig }) else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let attempt = try job.repository.attempt(id: job.attemptID)
        let journalURL = durableJobCoordinator.audioJournalURL(jobID: job.jobID)
        let temporaryWAVURL = durableJobCoordinator.audioJournalDirectoryURL
            .appendingPathComponent("\(job.jobID.uuidString)-\(UUID().uuidString).wav", isDirectory: false)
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
            engine: withSessionLock { speechRecognitionEngine },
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

    private func finishJournalAndClearSession(sessionID: UUID) {
        durableJobCoordinator.finishAndClearSession(sessionID: sessionID) { [weak self] error in
            self?.publishDiagnostic("Audiojournal konnte nicht geschlossen werden: \(error.localizedDescription)")
        }
    }

    private func ensureStartTaskActive(sessionID: UUID) throws {
        try Task.checkCancellation()
        guard sessionState.snapshot().sessionID == sessionID else {
            throw CancellationError()
        }
    }

    /// The hotkey cancellation path stays synchronous; app termination must await an async drain entry point.
    private func waitForJournalFinish() async {
        await durableJobCoordinator.waitForJournalFinish()
    }

    @discardableResult
    private func handleSessionEvent(_ event: SessionEvent) -> SessionEventDisposition {
        sessionState.handle(event)
    }

    @discardableResult
    private func handleSessionEvent(_ event: SessionEvent, forSessionID sessionID: UUID) -> SessionEventDisposition {
        withSessionLock {
            guard sessionState.snapshot().sessionID == sessionID else { return .ignoredStaleSession }
            return sessionState.handle(event)
        }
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
        let statusGeneration = withSessionLock { sessionStatusGeneration }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.prepareInstalledRuntime()
            } catch {
                self.publishStatus("Error", ifSessionStatusGenerationIs: statusGeneration)
                self.publishDiagnostic("ASR init failed: \(error.localizedDescription)")
                self.publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
            }
        }
    }

    func prepareRuntimeIfModelAvailable() {
        cancelRuntimeUnloadTask()
        publishDebug("runtime.prepare.begin")
        let statusGeneration = withSessionLock { sessionStatusGeneration }
        Task { [weak self] in
            guard let self else { return }
            await self.prepareRuntimeIfModelAvailable(statusGeneration: statusGeneration)
        }
    }

    private func prepareRuntimeIfModelAvailable(statusGeneration: UInt64) async {
        do {
            let runtime = try await prepareInstalledRuntime()
            let preparationState = withSessionLock {
                let session = sessionState.snapshot()
                return (
                    isPrepared: runtimePrepared,
                    isPreparing: runtimePreparationGeneration != nil,
                    hasActiveSession: isRunning(state: session.state) || isStarting(state: session.state))
            }
            guard !preparationState.isPrepared,
                  !preparationState.isPreparing,
                  !preparationState.hasActiveSession else { return }
            let bootstrapModel = runtime.modelsDirectoryURL.appendingPathComponent(
                runtime.defaultModelFileName)
            guard FileManager.default.fileExists(atPath: bootstrapModel.path) else {
                publishDiagnostic("Standard speech model is not installed yet.")
                publishDebug("runtime.prepare.skip model_missing=\(runtime.defaultModelFileName)")
                return
            }
            let bootstrapConfig = speechRuntimeConfigurationResolver.bootstrapConfiguration(
                modelID: LocalVoiceModelCatalog.defaultModelID,
                threadCount: max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
            let generation = UUID()
            let engineState = withSessionLock {
                () -> (engine: any SpeechRecognitionEngine, previous: (any SpeechRecognitionEngine)?)? in
                let session = sessionState.snapshot()
                guard runtimePreparationGeneration == nil,
                      !isRunning(state: session.state),
                      !isStarting(state: session.state) else { return nil }
                runtimePreparationGeneration = generation
                runtimePreparationTask = nil
                guard speechRecognitionEngineRuntime != .whisperCpp else {
                    return (speechRecognitionEngine, nil)
                }
                let previous = speechRecognitionEngine
                let replacement = SpeechRecognitionEngineFactory.makeDefault()
                speechRecognitionEngine = replacement
                speechRecognitionEngineRuntime = .whisperCpp
                loadedModelPath = nil
                loadedConfig = nil
                runtimePrepared = false
                return (replacement, previous)
            }
            guard let engineState else { return }
            if let previous = engineState.previous {
                invalidateASRCallbacks()
                previous.releaseResources()
            }
            let engine = engineState.engine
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
                    self.bindEngineCallbacks(forSessionID: nil)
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
                    self.publishStatus("Error", ifSessionStatusGenerationIs: statusGeneration)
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
            publishStatus("Error", ifSessionStatusGenerationIs: statusGeneration)
            publishDiagnostic("ASR init failed: \(error.localizedDescription)")
            publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
        }
    }

    private func prepareInstalledRuntime() async throws -> InstalledWhisperRuntime {
        let preparation = withSessionLock {
            () -> (
                runtime: InstalledWhisperRuntime?,
                task: Task<InstalledWhisperRuntime, Error>?,
                generation: UUID?
            ) in
            if let installedRuntime {
                return (installedRuntime, nil, nil)
            }
            if let task = installedRuntimePreparationTask,
               let generation = installedRuntimePreparationGeneration {
                return (nil, task, generation)
            }
            let generation = UUID()
            let task = Task.detached(priority: .utility) {
                try Self.prepareInstalledRuntimeOnBackgroundExecutor()
            }
            installedRuntimePreparationTask = task
            installedRuntimePreparationGeneration = generation
            return (nil, task, generation)
        }
        if let runtime = preparation.runtime { return runtime }
        guard let task = preparation.task, let generation = preparation.generation else {
            throw DictationRuntimeError.invalidAudioPipeline
        }

        do {
            let runtime = try await task.value
            withSessionLock {
                guard installedRuntimePreparationGeneration == generation else { return }
                installedRuntime = runtime
                installedRuntimePreparationTask = nil
                installedRuntimePreparationGeneration = nil
            }
            publishDiagnostic("ASR CLI runtime ready.")
            publishDebug("runtime.prepare.cli_synced")
            return runtime
        } catch {
            withSessionLock {
                guard installedRuntimePreparationGeneration == generation else { return }
                installedRuntimePreparationTask = nil
                installedRuntimePreparationGeneration = nil
            }
            throw error
        }
    }

    private static func prepareInstalledRuntimeOnBackgroundExecutor() throws -> InstalledWhisperRuntime {
        let runtime = try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
            bundle: .main,
            appName: "WisprLocal"
        )
        try BundledWhisperRuntimeInstaller.validateRuntimeCLI(
            at: runtime.cliURL,
            timeout: 5
        )
        return runtime
    }

    private func installedWhisperModelFileNames(in directoryURL: URL) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        return Set(files.filter { $0.pathExtension.lowercased() == "bin" }.map(\.lastPathComponent))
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
                sessionID: session.sessionID,
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state))
        }

        if snapshot.isStarting {
            guard let sessionID = snapshot.sessionID else { return }
            cancelActiveSession(sessionID: sessionID)
            publishStatus("Idle", forSessionID: sessionID)
            publishDiagnostic("Start wurde abgebrochen.")
            return
        }

        if snapshot.isRunning {
            guard let sessionID = snapshot.sessionID else { return }
            Task {
                await stop(sessionID: sessionID)
            }
            return
        }

        start(options: options)
    }

    func cancel() {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                sessionID: session.sessionID,
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state))
        }

        guard snapshot.isStarting || snapshot.isRunning else {
            publishDiagnostic(DictationRuntimeError.notRunning.localizedDescription)
            return
        }

        publishDebug("dictation.cancel.begin")
        guard let sessionID = snapshot.sessionID else { return }
        cancelActiveSession(sessionID: sessionID)
        publishStatus("Idle", forSessionID: sessionID)
        publishDiagnostic("Diktat wurde abgebrochen.")
        publishDebug("dictation.cancel.completed")
    }

    func finishDictationAndPrepareForTermination() async {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state),
                sessionID: session.sessionID,
                startTask: startTask)
        }
        if snapshot.isRunning {
            if let sessionID = snapshot.sessionID {
                await stop(sessionID: sessionID)
            }
        } else if snapshot.isStarting {
            if let sessionID = snapshot.sessionID {
                cancelActiveSession(sessionID: sessionID)
            }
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
                sessionID: session.sessionID,
                startTask: startTask)
        }
        if snapshot.isStarting || snapshot.isRunning {
            if let sessionID = snapshot.sessionID {
                cancelActiveSession(sessionID: sessionID)
            }
            await snapshot.startTask?.value
        }
        await waitForJournalFinish()
    }

    private func cancelActiveSession(sessionID: UUID) {
        let cancellation = withSessionLock { () -> (Task<Void, Never>?, Bool) in
            guard sessionState.snapshot().sessionID == sessionID else { return (nil, false) }
            _ = sessionState.handle(.cancelRequested(sessionID: sessionID))
            return (startTask, true)
        }
        guard cancellation.1 else { return }
        invalidateLiveInsertionTasks()
        drainLiveInsertionQueue()
        let pendingStartTask = cancellation.0
        pendingStartTask?.cancel()
        speechRecognitionEngine.cancelStreaming()
        do {
            try updateDurableState(
                sessionID: sessionID,
                jobState: .interrupted,
                attemptState: .interrupted,
                failureMessage: nil)
        } catch is CancellationError {
            // The durable job belongs to a different session.
        } catch {
            publishDiagnostic("Diktatstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        do {
            try stopAudioCapture()
        } catch {
            publishDiagnostic("Audioaufnahme konnte nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
        }
        processQueue.sync {}
        do {
            try processQueue.sync { try flushAudioJournalBuffer() }
        } catch {
            publishDiagnostic("Gesichertes Audio konnte nicht vollständig geschrieben werden: \(error.localizedDescription)")
        }
        if cleanupSession(sessionID: sessionID), pendingStartTask == nil {
            finishJournalAndClearSession(sessionID: sessionID)
        }
    }

    private func makeStartTask(
        sessionID: UUID,
        options: DictationStartOptions,
        reprocessTask: Task<Void, Error>?
    ) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.withSessionLock {
                    guard self.startTaskSessionID == sessionID else { return }
                    self.startTask = nil
                    self.startTaskSessionID = nil
                }
            }

            guard !Task.isCancelled,
                  self.sessionState.snapshot().sessionID == sessionID else {
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            if let reprocessTask {
                do {
                    try await reprocessTask.value
                } catch is CancellationError {
                    // Foreground dictation deliberately cancels background reprocessing.
                } catch {
                    publishDiagnostic(
                        "Hintergrund-Wiederverarbeitung wurde vor dem Diktat nicht abgeschlossen: \(error.localizedDescription)")
                }
            }
            await self.waitForJournalFinish()
            guard !Task.isCancelled,
                  self.sessionState.snapshot().sessionID == sessionID else {
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            let micGranted = await requestMicrophonePermission()
            guard !Task.isCancelled,
                  self.sessionState.snapshot().sessionID == sessionID else {
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            publishPermissionInteractionFinished()
            self.publishDebug("permissions.microphone granted=\(micGranted)")
            guard micGranted else {
                guard handleSessionEvent(
                    .permissionChanged(sessionID: sessionID, granted: false),
                    forSessionID: sessionID) == .applied else { return }
                publishStatus("Error", forSessionID: sessionID)
                publishDiagnostic(
                    DictationRuntimeError.microphonePermissionDenied.localizedDescription)
                cleanupSession(sessionID: sessionID)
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
                withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID else { return }
                    self.accessibilityPermissionGranted = accessibilityGranted
                }

                let modelRequiresOfflineTranscription =
                    options.selectedVoiceProviderID == VoiceProviderID.nvidiaParakeet.rawValue
                let requestedMode: DictationMode = modelRequiresOfflineTranscription
                    ? .finalize : options.mode
                let effectiveMode: DictationMode = accessibilityGranted ? requestedMode : .finalize
                let mode: SessionMode = effectiveMode == .streaming
                    ? .streamingInsert : .finalizeInsert
                guard handleSessionEvent(
                    .modeResolved(sessionID: sessionID, mode: mode),
                    forSessionID: sessionID) == .applied else { throw CancellationError() }
                try await configureEngine(
                    for: options,
                    runtimeMode: effectiveMode,
                    sessionID: sessionID)
                try ensureStartTaskActive(sessionID: sessionID)

                if accessibilityGranted {
                    var lockedTarget = try? captureFocusedTextTarget()
                    if lockedTarget == nil {
                        lockedTarget = resolveAvailableTextTarget()
                    }
                    withSessionLock {
                        guard self.sessionState.snapshot().sessionID == sessionID else { return }
                        self.target = lockedTarget
                        let sessionSnapshot = self.sessionState.snapshot()
                        let bindingID = lockedTarget == nil
                            ? nil : (sessionSnapshot.targetBindingID ?? UUID())
                        _ = self.sessionState.handle(
                            .targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID))
                        self.waitingForInsertionTarget = lockedTarget == nil
                    }
                    if lockedTarget == nil {
                        publishDiagnostic(
                            "Kein Textfeld aktiv. Das Diktat startet trotzdem und wartet auf ein fokussiertes Ziel."
                        )
                        schedulePendingStreamingInsertionIfNeeded()
                    }
                } else {
                    withSessionLock {
                        guard self.sessionState.snapshot().sessionID == sessionID else { return }
                        self.target = nil
                        _ = self.sessionState.handle(
                            .targetAvailabilityChanged(sessionID: sessionID, bindingID: nil))
                        self.waitingForInsertionTarget = false
                    }
                    if requiresDirectInsertion {
                        publishDiagnostic(
                            "Bedienungshilfen fehlen. Das Diktat läuft im eingeschränkten Modus ohne direktes Einfügen."
                        )
                    }
                }
                withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID else { return }
                    self.runningLocale = options.language.locale
                    self.currentOptions = options
                    self.pausedMediaAppIdentifiers.removeAll()
                    self.latestInsertedPreview = ""
                    self.speechActivityDetected = false
                    self.speechChunkStreak = 0
                    self.maxObservedRMS = 0
                    self.maxObservedPeak = 0
                    self.audioPreprocessor.reset()
                    self.stableCommitter = self.speechRuntimeConfigurationResolver
                        .makeStreamingCommitStabilizer(for: options, runtimeMode: effectiveMode)
                    self.snippetMatcher = DefaultSnippetMatcher(rules: options.snippetRules)
                }

                try ensureStartTaskActive(sessionID: sessionID)
                try beginDurableJob(options: options, runtimeMode: effectiveMode, sessionID: sessionID)
                try ensureStartTaskActive(sessionID: sessionID)
                try speechRecognitionEngine.startStreamingForFileTranscription()
                try ensureStartTaskActive(sessionID: sessionID)
                processQueue.sync { self.durableJobCoordinator.clearAudioJournalBuffer() }
                if options.muteMusicWhileDictating {
                    pauseMediaPlaybackBestEffort()
                }
                try startAudioCapture()
                try ensureStartTaskActive(sessionID: sessionID)
                publishDebug(
                    "dictation.start.ready effectiveMode=\(effectiveMode == .streaming ? "streaming" : "finalize")"
                )

                withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID else { return }
                    _ = self.sessionState.handle(.recordingStarted(sessionID: sessionID))
                }
                publishSessionActivity(true)
                publishStatus("Recording", forSessionID: sessionID)
                playSoundFeedback(.started, settings: options.soundFeedback)
                let modeText = effectiveMode == .streaming ? "Streaming Insert" : "Finalize Insert"
                let translationText =
                    options.translationOutput == .english ? ", translated to English" : ""
                publishDiagnostic(
                    "Recording (\(modeText), \(options.language.displayName)\(translationText))")
            } catch is CancellationError {
                guard self.sessionState.snapshot().sessionID == sessionID else {
                    finishJournalAndClearSession(sessionID: sessionID)
                    return
                }
                do {
                    try stopAudioCapture()
                } catch {
                    publishDiagnostic("Audioaufnahme konnte beim Abbruch nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
                }
                do {
                    try updateDurableState(
                        sessionID: sessionID,
                        jobState: .interrupted,
                        attemptState: .interrupted,
                        failureMessage: nil)
                } catch {
                    publishDiagnostic("Abbruchstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
                }
                cleanupSession(sessionID: sessionID)
                finishJournalAndClearSession(sessionID: sessionID)
            } catch {
                abortSession(
                    reason: "Start failed: \(error.localizedDescription)",
                    requiredActiveSession: sessionID)
            }
        }
    }

    func start(options: DictationStartOptions) {
        publishDebug(
            "dictation.start.requested mode=\(options.mode == .streaming ? "streaming" : "finalize") language=\(options.language.rawValue) translation=\(options.translationOutput.rawValue) performance=\(options.performance.rawValue)"
        )
        cancelRuntimeUnloadTask()
        let startDecision = withSessionLock { () -> (String?, Task<Void, Error>?) in
            let sessionSnapshot = sessionState.snapshot()
            if audioArtifactCleanupInProgress || sessionCleanupGate.isActive || abortInProgress {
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
            asrCallbackBinding.invalidate()
            latestSessionStatusID = sessionID
            sessionStatusGeneration &+= 1
            terminalSessionStatusID = nil
            let reprocessTask = activeReprocessTask
            startTask = makeStartTask(
                sessionID: sessionID,
                options: options,
                reprocessTask: reprocessTask)
            startTaskSessionID = sessionID
            return (nil, reprocessTask)
        }

        if let startPermissionMessage = startDecision.0 {
            publishDiagnostic(startPermissionMessage)
            return
        }

        startDecision.1?.cancel()
    }

    func stop() async {
        let sessionSnapshot = sessionState.snapshot()
        guard isRunning(state: sessionSnapshot.state), let sessionID = sessionSnapshot.sessionID else {
            publishDiagnostic(DictationRuntimeError.notRunning.localizedDescription)
            return
        }
        await stop(sessionID: sessionID)
    }

    private func stop(sessionID: UUID) async {
        let sessionSnapshot = sessionState.snapshot()
        guard sessionSnapshot.sessionID == sessionID,
              isRunning(state: sessionSnapshot.state) else { return }

        do {
            publishDebug("dictation.stop.begin")
            guard handleSessionEvent(.stopRequested(sessionID: sessionID), forSessionID: sessionID) == .applied else { return }
            try stopAudioCapture()
            try await finishAudioJournal()
            try ensureSessionActive(sessionID)
            try updateDurableState(
                sessionID: sessionID,
                jobState: .processing,
                attemptState: .running,
                checkpointStage: "audio-ready",
                failureMessage: nil)
            let final = try await transcribeFinalizedAudioJournal()
            try ensureSessionActive(sessionID)
            let detectedLanguageCode = resolvedLanguageCode(from: final)
            try persistASRCheckpoint(
                transcript: final.text,
                recognizedLanguageCode: detectedLanguageCode,
                sessionID: sessionID)
            insertionQueue.sync {}
            await waitForLiveInsertionTasks()
            try ensureSessionActive(sessionID)
            let effectiveLocale = locale(for: detectedLanguageCode) ?? runningLocale
            let finalProcessing = await FinalTextPipeline().process(
                text: final.text,
                locale: effectiveLocale,
                snippetMatcher: withSessionLock { snippetMatcher },
                aiService: withSessionLock { aiProcessingService },
                configuration: currentAIProcessingConfiguration(),
                context: withSessionLock { currentOptions?.finalContextText },
                dictionaryTerms: withSessionLock { currentOptions?.dictionaryTerms ?? [] },
                aiDisabledReason: "Final AI processing is skipped while live insertion is active.")
            try ensureSessionActive(sessionID)
            let finalText = finalProcessing.transcript
            _ = handleSessionEvent(.finalSegment(sessionID: sessionID, text: finalText), forSessionID: sessionID)

            if shouldDiscardTranscript(finalText) {
                try discardDurableJob(sessionID: sessionID)
                publishTranscript("")
                publishStatus("Idle", forSessionID: sessionID)
                publishDiagnostic(
                    "Kein verwertbares Sprachsignal erkannt. Das Transkript wurde verworfen.")
                playSoundFeedback(
                    .stopped, settings: withSessionLock { currentOptions?.soundFeedback })
                finishSessionDelivery(.historyOnlyNoTarget, sessionID: sessionID)
                cleanupSession(sessionID: sessionID)
                return
            }

            try ensureSessionActive(sessionID)
            let durableJobID = try persistFinalResult(finalText, sessionID: sessionID)
            let deliveryOutcome = await deliverFinalText(finalText)
            try ensureSessionActive(sessionID)
            finishSessionDelivery(deliveryOutcome, sessionID: sessionID)

            publishTranscript(finalText)
            emitProcessingDiagnosticIfNeeded(finalProcessing.outcome, stage: .final)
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
            publishStatus("Idle", forSessionID: sessionID)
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
                        sessionID: sessionID,
                        jobState: .interrupted,
                        attemptState: .interrupted,
                        failureMessage: nil)
                } catch {
                    publishDiagnostic("Abbruchstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
                }
                cleanupSession(sessionID: sessionID)
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            _ = handleSessionEvent(
                .sessionFailed(sessionID: sessionID, reason: error.localizedDescription),
                forSessionID: sessionID)
            do {
                try updateDurableState(
                    sessionID: sessionID,
                    jobState: .failed,
                    attemptState: .failed,
                    failureMessage: error.localizedDescription)
            } catch {
                publishDiagnostic("Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
            }
            if recoverTranscriptAfterStopFailure(error, sessionID: sessionID) {
                cleanupSession(sessionID: sessionID)
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            abortSession(
                reason: "Stop failed: \(error.localizedDescription)",
                requiredActiveSession: sessionID)
            return
        }

        cleanupSession(sessionID: sessionID)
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

    private func handlePartialText(_ partial: PartialTranscript, sessionID: UUID) {
        let sessionSnapshot = sessionState.snapshot()
        guard sessionSnapshot.sessionID == sessionID,
              isRunning(state: sessionSnapshot.state),
              runningMode(sessionSnapshot.mode) == .streaming
        else { return }
        guard handleSessionEvent(
            .partialSegment(sessionID: sessionID, text: partial.text),
            forSessionID: sessionID) == .applied else {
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
        audioCaptureService.onChunk = { [weak self] chunk in
            guard let self else { return }
            self.processQueue.sync {
                guard self.sessionState.snapshot().sessionID == sessionID else { return }
                self.handleAudioSamples(chunk.pcm16kMonoFloat, sessionID: sessionID)
            }
        }
        audioCaptureService.onInterruption = { [weak self] event in
            let reason: String
            switch event {
            case .began(let message): reason = message
            case .ended: reason = "Audioaufnahme wurde unterbrochen."
            case .routeChanged(let message): reason = message
            }
            Task { [weak self] in
                guard let self else { return }
                _ = self.handleSessionEvent(
                    .audioInterrupted(sessionID: sessionID, reason: reason),
                    forSessionID: sessionID)
                self.abortSession(
                    reason: "Audioaufnahme fehlgeschlagen: \(reason)",
                    requiredActiveSession: sessionID)
            }
        }
        try audioCaptureService.start()
        publishDebug("audio.capture.started sampleRate=16000 channels=1")
    }

    private func stopAudioCapture() throws {
        try audioCaptureService.stop()
        publishDebug("audio.capture.stopped")
    }

    private func handleAudioSamples(_ audioSamples: [Float], sessionID: UUID) {
        let sessionSnapshot = sessionState.snapshot()
        guard sessionSnapshot.sessionID == sessionID else { return }
        let isCurrentlyRunning = isRunning(state: sessionSnapshot.state)
        guard !audioSamples.isEmpty else { return }
        if durableJobCoordinator.isAudioJournalOpen {
            do {
                try appendToAudioJournal(audioSamples, sessionID: sessionID)
            } catch {
                Task { [weak self] in
                    self?.abortSession(
                        reason: "Audio journal could not accept captured audio: \(error.localizedDescription)",
                        requiredActiveSession: sessionID)
                }
                return
            }
        }
        guard isCurrentlyRunning else { return }

        updateSpeechActivityState(samples: audioSamples)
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
            _ = handleSessionEvent(.audioChunk(sessionID: sessionID), forSessionID: sessionID)
            try speechRecognitionEngine.pushAudioPCM16kMono(
                processed.samples, frameCount: processed.samples.count)
        } catch {
            _ = handleSessionEvent(
                .audioInterrupted(sessionID: sessionID, reason: error.localizedDescription),
                forSessionID: sessionID)
            Task { [weak self] in
                self?.abortSession(
                    reason: "Audio push failed: \(error.localizedDescription)",
                    requiredActiveSession: sessionSnapshot.sessionID)
            }
        }
    }

    private func updateSpeechActivityState(samples: [Float]) {
        let frameCount = samples.count
        guard frameCount > 0 else { return }

        var sumSquares: Float = 0
        var peak: Float = 0
        for index in 0..<frameCount {
            let sample = samples[index]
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

    private func configureEngine(
        for options: DictationStartOptions,
        runtimeMode: DictationMode,
        sessionID: UUID
    )
        async throws
    {
        try await waitForRuntimePreparation()
        try Task.checkCancellation()

        if let selectedDescriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true
        ), selectedDescriptor.runtime == .fluidAudio {
            try await configureFluidEngine(options: options, runtimeMode: runtimeMode, sessionID: sessionID)
            return
        }
        let runtime = try await prepareInstalledRuntime()
        var availableModelFiles = try installedWhisperModelFileNames(in: runtime.modelsDirectoryURL)
        if let parakeetModel = try? VoiceModelInstaller.parakeetModelURL(
            fileName: "parakeet-tdt-0.6b-v3.q8_0.gguf"),
            FileManager.default.fileExists(atPath: parakeetModel.path) {
            availableModelFiles.insert(parakeetModel.lastPathComponent)
        }
        let resolution = try speechRuntimeConfigurationResolver.resolve(
            options: options,
            runtimeMode: runtimeMode,
            runtime: runtime,
            availableModelFiles: availableModelFiles)
        let modelDescriptor = resolution.modelDescriptor
        let modelFile = resolution.modelFileName
        let modelURL = try speechModelArtifactLocator.resolve(
            for: modelDescriptor,
            modelFileName: modelFile,
            whisperModelsDirectoryURL: runtime.modelsDirectoryURL)

        let config = resolution.asrConfiguration
        let targetRuntime = modelDescriptor.runtime

        if withSessionLock({
            loadedModelPath == modelURL && loadedConfig == config
                && speechRecognitionEngineRuntime == targetRuntime
        }) {
            bindEngineCallbacks(forSessionID: sessionID)
            publishDebug("engine.configure.reuse model=\(modelURL.lastPathComponent)")
            return
        }

        let currentEngineState = withSessionLock {
            (engine: speechRecognitionEngine, runtime: speechRecognitionEngineRuntime)
        }
        if currentEngineState.runtime != targetRuntime {
            invalidateASRCallbacks()
            currentEngineState.engine.releaseResources()
            let newEngine = try SpeechRecognitionEngineFactory.make(for: modelDescriptor)
            withSessionLock {
                speechRecognitionEngine = newEngine
                speechRecognitionEngineRuntime = targetRuntime
            }
        }
        let engine = withSessionLock { speechRecognitionEngine }
        try await engine.prepare(modelAt: modelURL, config: config)
        try ensureStartTaskActive(sessionID: sessionID)
        withSessionLock {
            loadedModelPath = modelURL
            loadedConfig = config
            runtimePrepared = true
        }
        bindEngineCallbacks(forSessionID: sessionID)
        publishDebug(
            "engine.configure.loaded model=\(modelURL.lastPathComponent) latency=\(config.latencyProfile.rawValue) threads=\(config.threadCount) beam=\(config.beamSize) chunkMs=\(config.chunkMilliseconds)"
        )
    }

    private func waitForRuntimePreparation() async throws {
        while true {
            let preparation = withSessionLock {
                (task: runtimePreparationTask, isPreparing: runtimePreparationGeneration != nil)
            }
            if let task = preparation.task {
                await task.value
                try Task.checkCancellation()
                continue
            }
            guard preparation.isPreparing else { return }
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    private func bindEngineCallbacks(forSessionID sessionID: UUID?) {
        let engine = withSessionLock { speechRecognitionEngine }
        let generation = asrCallbackBinding.bind(engine: engine, sessionID: sessionID)
        engine.onPartial = { [weak self, weak engine] partial in
            guard let self, let engine,
                  self.isCurrentASRCallback(generation, sessionID: sessionID, engine: engine),
                  let sessionID else { return }
            self.handlePartialText(partial, sessionID: sessionID)
        }
        engine.onFailure = { [weak self, weak engine] error in
            guard let self, let engine, let sessionID,
                  self.isCurrentASRCallback(generation, sessionID: sessionID, engine: engine) else { return }
            self.abortSession(
                reason: "Live transcription failed: \(error.localizedDescription)",
                requiredActiveSession: sessionID)
        }
        engine.onDiagnostic = { [weak self, weak engine] diagnostic in
            guard let self, let engine,
                  self.isCurrentASRCallback(generation, sessionID: sessionID, engine: engine) else { return }
            self.publishDebug(diagnostic)
        }
    }

    private func invalidateASRCallbacks() {
        asrCallbackBinding.invalidate()
    }

    private func isCurrentASRCallback(
        _ generation: UInt64,
        sessionID: UUID?,
        engine: SpeechRecognitionEngine
    ) -> Bool {
        guard asrCallbackBinding.accepts(
            generation: generation,
            sessionID: sessionID,
            engine: engine) else { return false }
        return withSessionLock {
            guard speechRecognitionEngine === engine else { return false }
            guard let sessionID else { return true }
            return sessionState.snapshot().sessionID == sessionID
        }
    }

    func releaseModelBeforeRemoval(modelID: String) throws {
        guard !withSessionLock({ runtimePreparationGeneration != nil }) else {
            throw ASREngineError.backendUnavailable(
                "Wait for speech model preparation to finish before removing it.")
        }
        guard withSessionLock({ loadedConfig?.modelID == modelID }) else { return }
        let session = sessionState.snapshot()
        guard !isRunning(state: session.state), !isStarting(state: session.state) else {
            throw ASREngineError.backendUnavailable("Stop dictation before removing the active model.")
        }
        cancelRuntimeUnloadTask()
        invalidateASRCallbacks()
        let replacementState = try withSessionLock { () throws -> (any SpeechRecognitionEngine, VoiceModelRuntime) in
            (try SpeechRecognitionEngineFactory.make(for: speechRecognitionEngineRuntime), speechRecognitionEngineRuntime)
        }
        let currentEngine = withSessionLock { speechRecognitionEngine }
        currentEngine.releaseResources()
        withSessionLock {
            speechRecognitionEngine = replacementState.0
            speechRecognitionEngineRuntime = replacementState.1
        }
        bindEngineCallbacks(forSessionID: nil)
        withSessionLock {
            loadedModelPath = nil
            loadedConfig = nil
            runtimePrepared = false
        }
    }

    private func configureFluidEngine(
        options: DictationStartOptions,
        runtimeMode: DictationMode,
        sessionID: UUID
    ) async throws {
        guard let descriptor = LocalVoiceModelCatalog.model(id: options.selectedVoiceModelID, includeParakeet: true),
              descriptor.localFileName != nil,
              descriptor.runtime == .fluidAudio
        else { throw ASREngineError.modelNotLoaded }
        guard speechRuntimeConfigurationResolver.model(descriptor, supports: options.language) else {
            throw ASREngineError.backendUnavailable("Choose a supported language or explicitly select another installed model.")
        }
        let url = try speechModelArtifactLocator.resolve(for: descriptor)
        let config = ASRConfig(languageHint: options.language.asrHint, initialPrompt: nil,
            translationMode: .original, modelID: descriptor.id,
            latencyProfile: runtimeMode == .streaming ? .streaming : .quality)
        if withSessionLock({
            loadedModelPath == url && loadedConfig == config
                && speechRecognitionEngineRuntime == .fluidAudio
        }) {
            bindEngineCallbacks(forSessionID: sessionID)
            return
        }
        publishStatus("Preparing speech model", forSessionID: sessionID)
        publishDiagnostic("Preparing speech model for the Neural Engine. The first preparation can take several minutes.")
        let engine = try SpeechRecognitionEngineFactory.make(for: descriptor)
        do {
            try await Task.detached {
                try await engine.prepare(modelAt: url, config: config)
            }.value
            try ensureStartTaskActive(sessionID: sessionID)
        } catch {
            engine.releaseResources()
            throw error
        }
        invalidateASRCallbacks()
        let currentEngine = withSessionLock { speechRecognitionEngine }
        currentEngine.releaseResources()
        withSessionLock {
            speechRecognitionEngine = engine
            speechRecognitionEngineRuntime = descriptor.runtime
        }
        bindEngineCallbacks(forSessionID: sessionID)
        withSessionLock {
            loadedModelPath = url
            loadedConfig = config
            runtimePrepared = true
        }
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

    @discardableResult
    private func cleanupSession(sessionID: UUID) -> Bool {
        let claimed = withSessionLock { () -> Bool in
            guard sessionState.snapshot().sessionID == sessionID,
                  sessionCleanupGate.claim(sessionID: sessionID) else { return false }
            asrCallbackBinding.invalidate()
            if terminalSessionStatusID != sessionID {
                sessionStatusGeneration &+= 1
                terminalSessionStatusID = sessionID
            }
            return true
        }
        guard claimed else { return false }
        publishDebug("dictation.cleanup.begin")
        do {
            try stopAudioCapture()
        } catch {
            publishDiagnostic("Audioaufnahme konnte beim Aufräumen nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
        }
        processQueue.sync {}
        _ = sessionCleanupGate.registerJournalFinish(sessionID: sessionID) {
            finishJournalAndClearSession(sessionID: sessionID)
        }
        let tasksToCancel = withSessionLock { () -> (Task<Void, Never>?, Task<Void, Never>?, UInt64)? in
            guard sessionState.snapshot().sessionID == sessionID else { return nil }
            let startTask = self.startTask
            let pendingTask = self.pendingStreamingInsertionTask
            if self.startTaskSessionID == sessionID {
                self.startTask = nil
                self.startTaskSessionID = nil
            }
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
        guard let tasksToCancel else {
            _ = sessionCleanupGate.release(sessionID: sessionID)
            return false
        }
        tasksToCancel.0?.cancel()
        tasksToCancel.1?.cancel()
        notifyLiveCoordinatorOfInvalidation(before: tasksToCancel.2)
        audioPreprocessor.reset()
        speechRecognitionEngine.resetStreaming()
        resumeMediaPlaybackBestEffort()
        stableCommitter.reset()
        publishSessionActivity(false)
        scheduleRuntimeUnloadIfNeeded()
        _ = sessionCleanupGate.release(sessionID: sessionID)
        publishDebug("dictation.cleanup.end")
        return true
    }

    private func isTransientAILiveFailure(reason: String) -> Bool {
        let lowered = reason.lowercased()
        return lowered.contains("verbindung zum server konnte nicht hergestellt werden")
            || lowered.contains("connection")
            || lowered.contains("timed out")
            || lowered.contains("timeout")
            || lowered.contains("network")
    }

    private func recoverTranscriptAfterStopFailure(_ error: Error, sessionID: UUID) -> Bool {
        let recoverySnapshot = withSessionLock { () -> (mode: DictationMode?, text: String, languageCode: String, sessionID: UUID?) in
            let session = sessionState.snapshot()
            return (
                mode: runningMode(session.mode),
                text: latestInsertedPreview.trimmingCharacters(in: .whitespacesAndNewlines),
                languageCode: currentOptions?.language.rawValue ?? "auto",
                sessionID: session.sessionID
            )
        }

        guard recoverySnapshot.sessionID == sessionID,
              recoverySnapshot.mode == .streaming, !recoverySnapshot.text.isEmpty else {
            return false
        }

        var durableJobID: UUID?
        do {
            durableJobID = try persistFinalResult(recoverySnapshot.text, sessionID: sessionID)
        } catch {
            publishDiagnostic("Geretteter Text konnte nicht in SQLite gesichert werden: \(error.localizedDescription)")
            durableJobID = withSessionLock {
                sessionState.snapshot().sessionID == sessionID ? activeJobID : nil
            }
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
        publishStatus("Idle", forSessionID: sessionID)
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

        invalidateASRCallbacks()
        speechRecognitionEngine.releaseResources()
        let replacement = SpeechRecognitionEngineFactory.makeDefault()
        withSessionLock {
            speechRecognitionEngine = replacement
            speechRecognitionEngineRuntime = .whisperCpp
        }
        bindEngineCallbacks(forSessionID: nil)
        publishDiagnostic(
            "ASR runtime war im Leerlauf zu lange inaktiv und wird beim nächsten Start neu geladen."
        )
        publishDebug("runtime.unload.completed")
    }

    private func abortSession(reason: String) {
        abortSession(reason: reason, requiredActiveSession: nil)
    }

    private func abortSession(reason: String, requiredActiveSession: UUID?) {
        let abortSessionID = withSessionLock { () -> UUID? in
            guard !abortInProgress, !sessionCleanupGate.isActive else { return nil }
            let session = sessionState.snapshot()
            if let requiredActiveSession {
                guard session.sessionID == requiredActiveSession,
                      isStarting(state: session.state) || isRunning(state: session.state) else { return nil }
            }
            guard isStarting(state: session.state) || isRunning(state: session.state)
                || activeJobID != nil || activeAttemptID != nil
                || durableJobCoordinator.hasActiveJobOrJournal
            else { return nil }
            guard let sessionID = session.sessionID else { return nil }
            abortInProgress = true
            return sessionID
        }
        guard let abortSessionID else { return }
        invalidateLiveInsertionTasks()
        drainLiveInsertionQueue()
        let feedback = withSessionLock { currentOptions?.soundFeedback }
        _ = handleSessionEvent(
            .sessionFailed(sessionID: abortSessionID, reason: reason),
            forSessionID: abortSessionID)
        do {
            try updateDurableState(
                sessionID: abortSessionID,
                jobState: .failed,
                attemptState: .failed,
                failureMessage: reason)
        } catch {
            publishDiagnostic("Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        speechRecognitionEngine.cancelStreaming()
        publishStatus("Error", forSessionID: abortSessionID)
        guard cleanupSession(sessionID: abortSessionID) else {
            withSessionLock { abortInProgress = false }
            return
        }
        finishJournalAndClearSession(sessionID: abortSessionID)
        publishDiagnostic(reason)
        playSoundFeedback(.failed, settings: feedback)
        withSessionLock { abortInProgress = false }
    }

    private func finishSessionDelivery(_ outcome: FinalTranscriptDeliveryOutcome, sessionID: UUID) {
        let operationID = UUID()
        switch outcome {
        case .failed(let reason):
            _ = handleSessionEvent(
                .insertFailed(sessionID: sessionID, operationID: operationID, reason: reason),
                forSessionID: sessionID)
        case .inserted, .copiedToClipboard, .historyOnlyNoTarget:
            _ = handleSessionEvent(
                .insertSucceeded(sessionID: sessionID, operationID: operationID),
                forSessionID: sessionID)
        }
    }

    private func publishStatus(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(value)
        }
    }

    private func publishStatus(_ value: String, ifSessionStatusGenerationIs generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.withSessionLock({ self.sessionStatusGeneration == generation }) else { return }
            self.onStatus?(value)
        }
    }

    private func publishStatus(_ value: String, forSessionID sessionID: UUID) {
        let generation = withSessionLock { () -> UInt64? in
            guard latestSessionStatusID == sessionID else { return nil }
            let isTerminal = value == "Idle" || value == "Error"
            guard isTerminal || terminalSessionStatusID != sessionID else { return nil }
            if isTerminal { terminalSessionStatusID = sessionID }
            sessionStatusGeneration &+= 1
            return sessionStatusGeneration
        }
        guard let generation else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.withSessionLock({
                      self.latestSessionStatusID == sessionID
                          && self.sessionStatusGeneration == generation
                  }) else { return }
            self.onStatus?(value)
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
