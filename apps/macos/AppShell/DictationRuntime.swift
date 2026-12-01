import AIProcessingCore
import ASRCore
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

final class DictationRuntime: @unchecked Sendable {
    var onStatus: ((DictationRuntimeStatus) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onDebugEvent: ((String) -> Void)?
    var onTranscript: ((String) -> Void)?
    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)?
    var onSessionActivityChanged: ((Bool) -> Void)?
    /// Mikrofon-/AX-Dialoge oder TCC-Updates: UI soll `authorizationStatus` / AX erneut lesen.
    var onPermissionInteractionFinished: (() -> Void)?

    private let processQueue: DispatchQueue
    private let adapters: DictationRuntimeAdapters
    private let insertionQueue = DispatchQueue(label: "wispr.dictation.insert", qos: .userInitiated)
    private let insertionQueueKey = DispatchSpecificKey<Bool>()
    private let capabilityProfiler = CapabilityProfiler()
    private lazy var speechRuntimeConfigurationResolver = SpeechRuntimeConfigurationResolver(
        capabilityProfiler: capabilityProfiler)
    private lazy var speechEngineConfigurationCoordinator = SpeechEngineConfigurationCoordinator(
        runtimeController: SpeechRecognitionRuntimeController(
            initialEngine: adapters.initialSpeechEngine,
            initialRuntime: adapters.initialSpeechRuntime,
            engineFactory: adapters.makeSpeechEngine),
        configurationResolver: speechRuntimeConfigurationResolver,
        artifactLocator: speechModelArtifactLocator,
        bundledRuntimeCoordinator: bundledWhisperRuntimeCoordinator,
        sessionIsCurrent: { [weak self] sessionID in
            self?.sessionState.snapshot().sessionID == sessionID
        },
        ensureStartTaskActive: { [weak self] sessionID in
            guard let self else { throw CancellationError() }
            try self.ensureStartTaskActive(sessionID: sessionID)
        },
        eventHandlerProvider: { [weak self] in
            guard let self else { return { _ in } }
            return self.speechRuntimeEventHandler()
        },
        publishStatus: { [weak self] status, sessionID in
            self?.publishStatus(status, forSessionID: sessionID)
        },
        publishDiagnostic: { [weak self] message in
            self?.publishDiagnostic(message)
        },
        publishDebug: { [weak self] message in
            self?.publishDebug(message)
        })
    private let aiProcessingServiceSessionStore = AIProcessingServiceSessionStore(
        initialService: AIProcessingService())
    private let soundFeedbackPlayer = SoundFeedbackPlayer()
    private let sessionLock = NSLock()
    private lazy var runtimeRetentionCoordinator = SpeechRuntimeRetentionCoordinator(
        sleep: { nanoseconds in try await Task.sleep(nanoseconds: nanoseconds) })
    private let permissionService = RuntimePermissionService()
    private let focusedTextTargetService = FocusedTextTargetService()
    private let streamingTextInsertionService = StreamingTextInsertionService()
    private let finalTranscriptDeliveryService = FinalTranscriptDeliveryService()
    private let sessionJobStore: any DictationSessionJobStoring
    private let audioJournalStore: any DictationAudioJournalControlling
    let jobMaintenanceStore: any DictationJobMaintenanceStoring
    private let reprocessingJobStore: any DictationReprocessingJobStoring
    private let audioJournalArtifactAccess: any AudioJournalArtifactAccessing
    private let finalizationJobAccess: any DictationFinalizationJobAccessing
    private let audioCaptureSessionCoordinator: AudioCaptureSessionCoordinator
    private lazy var audioIngestionCoordinator = DictationAudioIngestionCoordinator(
        captureCoordinator: audioCaptureSessionCoordinator,
        audioJournalStore: audioJournalStore,
        audioProcessingCoordinator: audioProcessingCoordinator,
        sessionState: sessionState,
        audioConfigurationProvider: { [weak self] in
            guard let self else { return AudioProcessingConfiguration() }
            return self.withSessionLock {
                self.currentOptions?.audioProcessing ?? AudioProcessingConfiguration()
            }
        },
        engineProvider: { [weak self] in
            guard let self else { throw CancellationError() }
            return self.speechEngineConfigurationCoordinator.currentEngine()
        },
        sessionEventHandler: { [weak self] event, sessionID in
            self?.handleSessionEvent(event, forSessionID: sessionID) ?? .ignoredStaleSession
        },
        abortHandler: { [weak self] reason, sessionID in
            await self?.abortSession(reason: reason, requiredActiveSession: sessionID)
        })
    private var speechModelArtifactLocator: SpeechModelArtifactLocator {
        adapters.speechModelArtifactLocator
    }
    private let bundledWhisperRuntimeCoordinator = BundledWhisperCLIRuntimeCoordinator()
    private let mediaPlaybackService: MediaPlaybackService
    private let finalTranscriptAcceptancePolicy = FinalTranscriptAcceptancePolicy()
    private var jobOperationAdmission = DictationJobOperationAdmission()
    private let sessionCleanupGate = SessionCleanupGate()
    private let sessionStatusCoordinator = DictationSessionStatusCoordinator()
    private var activeReprocessJobID: UUID? { reprocessingCoordinator.activeJobID }
    private var activeReprocessTask: Task<Void, Error>? { reprocessingCoordinator.activeTask }
    private var abortInProgress = false

    private var activeJobID: UUID? { sessionJobStore.activeJobIdentity?.jobID }
    private var activeAttemptID: UUID? { sessionJobStore.activeJobIdentity?.attemptID }

    private let audioProcessingCoordinator = DictationAudioProcessingCoordinator()
    private let sessionState = SynchronizedSessionState()
    private var runningLocale: Locale = Locale(identifier: "de_DE")
    private var liveTextDeliveryState = LiveTextDeliveryState()
    private var isRunning: Bool {
        isRunning(state: sessionState.snapshot().state)
    }
    private func isRunning(state: SessionState) -> Bool {
        state.isRunning
    }
    private var isStarting: Bool { isStarting(state: sessionState.snapshot().state) }
    private func isStarting(state: SessionState) -> Bool { state.isStarting }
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
    private lazy var sessionLifecycleCoordinator = DictationSessionLifecycleCoordinator(
        operations: DictationSessionLifecycleOperations(
            cleanupIsActive: { [weak self] in self?.sessionCleanupGate.isActive ?? false },
            waitForCleanup: { [weak self] in await self?.sessionCleanupGate.waitUntilInactive() },
            admitCancellation: { [weak self] sessionID in
                guard let self else { return false }
                return self.withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID,
                          !self.sessionCleanupGate.isActive,
                          !self.abortInProgress else { return false }
                    return self.sessionState.handle(
                        .cancelRequested(sessionID: sessionID)) == .applied
                }
            },
            invalidateLiveInsertion: { [weak self] in self?.invalidateLiveInsertionTasks() },
            waitForInsertion: { [weak self] in await self?.waitForInsertionQueue() },
            cancelSpeech: { [weak self] in
                self?.speechEngineConfigurationCoordinator.currentEngine().cancelStreaming()
            },
            markInterrupted: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.updateDurableState(
                    sessionID: sessionID,
                    jobState: .interrupted,
                    attemptState: .interrupted,
                    failureMessage: nil)
            },
            stopAudioAndDrain: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.stopAudioCaptureAndDrain()
            },
            flushAudioJournal: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.flushAudioJournalBuffer()
            },
            cleanupSession: { [weak self] sessionID in
                await self?.cleanupSession(sessionID: sessionID) ?? false
            },
            finishJournal: { [weak self] sessionID in
                self?.finishJournalAndClearSession(sessionID: sessionID)
            },
            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) },
            admitAbort: { [weak self] requiredActiveSession in
                guard let self else { return nil }
                return self.withSessionLock { () -> UUID? in
                    guard !self.abortInProgress, !self.sessionCleanupGate.isActive else {
                        return nil
                    }
                    let session = self.sessionState.snapshot()
                    if let requiredActiveSession {
                        guard session.sessionID == requiredActiveSession,
                              session.state.isAbortable else { return nil }
                    }
                    guard self.isStarting(state: session.state) || self.isRunning(state: session.state)
                        || self.activeJobID != nil || self.activeAttemptID != nil
                        || self.audioJournalStore.hasActiveJobOrJournal,
                          let sessionID = session.sessionID else { return nil }
                    self.abortInProgress = true
                    return sessionID
                }
            },
            abortStillOwnsSession: { [weak self] sessionID in
                guard let self else { return false }
                return self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    return self.abortInProgress && !self.sessionCleanupGate.isActive
                        && session.sessionID == sessionID && session.state.isAbortable
                }
            },
            clearAbortAdmission: { [weak self] in
                guard let self else { return }
                self.withSessionLock { self.abortInProgress = false }
            },
            currentSoundFeedback: { [weak self] in
                guard let self else { return nil }
                return self.withSessionLock { self.currentOptions?.soundFeedback }
            },
            markFailed: { [weak self] sessionID, reason in
                _ = self?.handleSessionEvent(
                    .sessionFailed(sessionID: sessionID, reason: reason),
                    forSessionID: sessionID)
            },
            persistFailed: { [weak self] sessionID, reason in
                guard let self else { throw CancellationError() }
                try self.updateDurableState(
                    sessionID: sessionID,
                    jobState: .failed,
                    attemptState: .failed,
                    failureMessage: reason)
            },
            publishErrorStatus: { [weak self] sessionID in
                self?.publishStatus(.error, forSessionID: sessionID)
            },
            playFailureSound: { [weak self] settings in
                self?.playSoundFeedback(.failed, settings: settings)
            }))
    private var runtimePrepared: Bool {
        speechEngineConfigurationCoordinator.snapshot().loadedModelPath != nil
    }
    private let liveTranscriptUpdateCoordinator = LiveTranscriptUpdateCoordinator()
    private let textProcessor = DictationTextProcessor()
    private lazy var reprocessingCoordinator = DictationReprocessingCoordinator(
        jobStore: reprocessingJobStore,
        audioArtifacts: audioJournalArtifactAccess,
        speechModelArtifactLocator: speechModelArtifactLocator,
        textProcessor: textProcessor,
        aiServiceProvider: { [weak self] in
            guard let self else { throw DictationRuntimeError.invalidAudioPipeline }
            return self.aiProcessingServiceSessionStore.configured()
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
    private lazy var finalizeAudioCoordinator = FinalizeAudioCoordinator(
        jobStore: finalizationJobAccess,
        audioArtifacts: audioJournalArtifactAccess,
        engineProvider: { [weak self] in
            guard let self else { throw CancellationError() }
            return self.speechEngineConfigurationCoordinator.currentEngine()
        },
        transcriptionService: JournalFinalTranscriptionService(),
        asrConfigurationProvider: { [weak self] in
            guard let self else { return nil }
            return self.withSessionLock { self.loadedConfig }
        },
        languageFallbackProvider: { [weak self] in
            guard let self else { return "auto" }
            return self.withSessionLock { self.currentOptions?.language.rawValue ?? "auto" }
        },
        sessionValidator: { [weak self] sessionID in
            guard let self else { throw CancellationError() }
            try self.ensureSessionActive(sessionID)
        },
        diagnosticPublisher: { [weak self] message in
            self?.publishDiagnostic(message)
        })
    private lazy var finalTextUseCase = DictationFinalTextUseCase(
        sessionState: sessionState,
        textPipeline: FinalTextPipeline())
    private lazy var sessionStartCoordinator = DictationSessionStartCoordinator(
        operations: DictationSessionStartOperations(
            beginDurableJob: { [weak self] sessionID, options, runtimeMode in
                guard let self else { throw CancellationError() }
                try self.beginDurableJob(options: options, runtimeMode: runtimeMode, sessionID: sessionID)
            },
            ensureStartTaskActive: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.ensureStartTaskActive(sessionID: sessionID)
            },
            prepareStreamingTranscription: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.speechEngineConfigurationCoordinator.currentEngine()
                    .startStreamingForFileTranscription()
            },
            prepareAudioCapture: { [weak self] in
                guard let self else { return }
                await self.waitForProcessingQueue()
                self.audioJournalStore.clearAudioJournalBuffer()
            },
            mutePlayback: { [weak self] in
                self?.mediaPlaybackService.pausePlaybackForActivePlayers(
                    publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) })
            },
            startAudioCapture: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.startAudioCapture(sessionID: sessionID)
            }))
    private lazy var sessionFinalizationCoordinator = DictationSessionFinalizationCoordinator(
        operations: DictationSessionFinalizationOperations(
            drainAudioCapture: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.stopAudioCaptureAndDrain()
            },
            finalizeAudio: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                return try await self.finalizeAudioCoordinator.finalize(sessionID: sessionID)
            },
            waitForLiveInsertion: { [weak self] in
                guard let self else { return }
                await self.waitForInsertionQueue()
                await self.waitForLiveInsertionTasks()
            },
            ensureSessionActive: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.ensureSessionActive(sessionID)
            },
            makeFinalTextRequest: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                return try self.withSessionLock { () throws -> DictationFinalTextRequest in
                    guard let options = self.currentOptions,
                          let service = self.aiProcessingServiceSessionStore.service(forSessionID: sessionID) else {
                        throw DictationRuntimeError.invalidAudioPipeline
                    }
                    return DictationFinalTextRequest(
                        fallbackLocale: self.runningLocale,
                        snippetMatcher: self.snippetMatcher,
                        aiService: service,
                        configuration: options.aiProcessing,
                        context: options.finalContextText,
                        dictionaryTerms: options.dictionaryTerms,
                        aiDisabledReason: "Final AI processing is skipped while live insertion is active.")
                }
            },
            processFinalText: { [weak self] sessionID, transcript, request in
                guard let self else { throw CancellationError() }
                return try await self.finalTextUseCase.process(
                    sessionID: sessionID,
                    transcript: transcript,
                    request: request)
            }))
    private lazy var sessionStopCoordinator = DictationSessionStopCoordinator(
        operations: DictationSessionStopOperations(
            finalize: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                return try await self.sessionFinalizationCoordinator.finalize(sessionID: sessionID)
            },
            ensureSessionActive: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.ensureSessionActive(sessionID)
            },
            isSessionCurrent: { [weak self] sessionID in
                guard let self else { return false }
                return self.withSessionLock {
                    self.sessionState.snapshot().sessionID == sessionID
                }
            },
            shouldDiscardTranscript: { [weak self] text in
                self?.shouldDiscardTranscript(text) ?? false
            },
            discardDurableJob: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.discardDurableJob(sessionID: sessionID)
            },
            persistFinalResult: { [weak self] text, sessionID in
                guard let self else { throw CancellationError() }
                return try self.persistFinalResult(text, sessionID: sessionID)
            },
            deliverFinalText: { [weak self] text in
                await self?.deliverFinalText(text) ?? .failed("Diktat-Runtime ist nicht mehr verfügbar.")
            },
            finishSessionDelivery: { [weak self] outcome, sessionID in
                self?.finishSessionDelivery(outcome, sessionID: sessionID)
            },
            publishTranscript: { [weak self] text in self?.publishTranscript(text) },
            publishStatusIdle: { [weak self] sessionID in self?.publishStatus(.idle, forSessionID: sessionID) },
            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) },
            currentSoundFeedback: { [weak self] sessionID in
                guard let self else { return nil }
                return self.withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID else { return nil }
                    return self.currentOptions?.soundFeedback
                }
            },
            playStoppedSound: { [weak self] settings in
                self?.playSoundFeedback(.stopped, settings: settings)
            },
            emitProcessingDiagnostic: { [weak self] outcome in
                self?.emitProcessingDiagnosticIfNeeded(outcome, stage: .final)
            },
            finalEventMode: { [weak self] sessionID in
                guard let self else { return .finalize }
                return self.withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID else {
                        return .finalize
                    }
                    return self.currentOptions?.mode ?? .finalize
                }
            },
            publishFinalTranscript: { [weak self] event in self?.publishFinalTranscript(event) },
            publishDebug: { [weak self] message in self?.publishDebug(message) },
            markSessionFailed: { [weak self] sessionID, reason in
                _ = self?.handleSessionEvent(
                    .sessionFailed(sessionID: sessionID, reason: reason),
                    forSessionID: sessionID)
            },
            persistInterrupted: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.updateDurableState(
                    sessionID: sessionID,
                    jobState: .interrupted,
                    attemptState: .interrupted,
                    failureMessage: nil)
            },
            persistFailure: { [weak self] sessionID, reason in
                guard let self else { throw CancellationError() }
                try self.updateDurableState(
                    sessionID: sessionID,
                    jobState: .failed,
                    attemptState: .failed,
                    failureMessage: reason)
            },
            recoveryCandidate: { [weak self] sessionID in
                guard let self else { return nil }
                return self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    guard session.sessionID == sessionID else { return nil }
                    return DictationStopRecoveryCandidate(
                        mode: self.runningMode(session.mode),
                        text: self.liveTextDeliveryState.snapshot().latestPreview,
                        languageCode: self.currentOptions?.language.rawValue ?? "auto")
                }
            },
            activeJobID: { [weak self] sessionID in
                guard let self else { return nil }
                return self.withSessionLock {
                    guard self.sessionState.snapshot().sessionID == sessionID else { return nil }
                    return self.activeJobID
                }
            },
            cleanupSession: { [weak self] sessionID in
                _ = await self?.cleanupSession(sessionID: sessionID)
            },
            finishJournal: { [weak self] sessionID in
                self?.finishJournalAndClearSession(sessionID: sessionID)
            },
            abortSession: { [weak self] reason, sessionID in
                await self?.abortSession(reason: reason, requiredActiveSession: sessionID)
            }))
    private var snippetMatcher: DefaultSnippetMatcher?
    private var loadedConfig: ASRConfig? {
        speechEngineConfigurationCoordinator.snapshot().loadedConfig
    }
    private var currentOptions: DictationStartOptions?
    private var voiceModelActiveDuration: VoiceModelActiveDuration = .oneMinute
    private let pendingStreamingInsertionCoordinator = PendingStreamingInsertionCoordinator()
    private var lastRecoverableInsertDiagnosticAt: Date?
    private let liveAIResilienceCoordinator = LiveAIResilienceCoordinator()
    private var liveInsertionGeneration: UInt64 = 0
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
    private var accessibilityPermissionGranted = false
    private let pendingInsertionTimeoutNanoseconds: UInt64 = 5_000_000_000
    private let pendingInsertionPollNanoseconds: UInt64 = 150_000_000

    private let reprocessingOperation: (@Sendable (UUID) async throws -> Void)?
    private let microphonePermissionOperation: (@Sendable () async -> Bool)?

    convenience init(
        storageRootDirectory: URL? = nil,
        reprocessingOperation: (@Sendable (UUID) async throws -> Void)? = nil,
        microphonePermissionOperation: (@Sendable () async -> Bool)? = nil
    ) {
        self.init(
            storageRootDirectory: storageRootDirectory,
            reprocessingOperation: reprocessingOperation,
            microphonePermissionOperation: microphonePermissionOperation,
            adapters: .live())
    }

    convenience init(
        storageRootDirectory: URL?,
        reprocessingOperation: (@Sendable (UUID) async throws -> Void)?,
        microphonePermissionOperation: (@Sendable () async -> Bool)?,
        adapters: DictationRuntimeAdapters
    ) {
        let infrastructure = DictationRuntimeFactory.makeInfrastructure(
            storageRootDirectory: storageRootDirectory)
        self.init(
            processQueue: infrastructure.processQueue,
            sessionJobStore: infrastructure.durableJobCoordinator,
            audioJournalStore: infrastructure.durableJobCoordinator,
            jobMaintenanceStore: infrastructure.maintenanceStore,
            reprocessingJobStore: infrastructure.durableJobCoordinator,
            audioJournalArtifactAccess: infrastructure.audioJournalArtifactStore,
            finalizationJobAccess: infrastructure.durableJobCoordinator,
            reprocessingOperation: reprocessingOperation,
            microphonePermissionOperation: microphonePermissionOperation,
            adapters: adapters)
    }

    init(
        processQueue: DispatchQueue,
        sessionJobStore: any DictationSessionJobStoring,
        audioJournalStore: any DictationAudioJournalControlling,
        jobMaintenanceStore: any DictationJobMaintenanceStoring,
        reprocessingJobStore: any DictationReprocessingJobStoring,
        audioJournalArtifactAccess: any AudioJournalArtifactAccessing,
        finalizationJobAccess: any DictationFinalizationJobAccessing,
        reprocessingOperation: (@Sendable (UUID) async throws -> Void)?,
        microphonePermissionOperation: (@Sendable () async -> Bool)?,
        adapters: DictationRuntimeAdapters
    ) {
        self.adapters = adapters
        self.reprocessingOperation = reprocessingOperation
        self.microphonePermissionOperation = microphonePermissionOperation
        self.processQueue = processQueue
        insertionQueue.setSpecific(key: insertionQueueKey, value: true)
        self.sessionJobStore = sessionJobStore
        self.audioJournalStore = audioJournalStore
        self.jobMaintenanceStore = jobMaintenanceStore
        self.reprocessingJobStore = reprocessingJobStore
        self.audioJournalArtifactAccess = audioJournalArtifactAccess
        self.finalizationJobAccess = finalizationJobAccess
        self.audioCaptureSessionCoordinator = AudioCaptureSessionCoordinator(
            capture: adapters.audioCapture,
            processingQueue: processQueue,
            maximumBufferedFrames: 32_000)
        self.mediaPlaybackService = MediaPlaybackService.forCurrentMac()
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
        let configuration = try makeConfigurationSnapshot(options: options, sessionID: sessionID)
        let jobID = try withSessionLock {
            guard sessionState.snapshot().sessionID == sessionID,
                  !sessionCleanupGate.isActive,
                  !abortInProgress else { throw CancellationError() }
            return try sessionJobStore.begin(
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
        options: DictationStartOptions,
        sessionID: UUID
    ) throws -> DictationConfigurationSnapshot {
        guard let config = withSessionLock({ loadedConfig }) else {
            throw ASREngineError.modelNotLoaded
        }
        let descriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true)
        guard let aiService = aiProcessingServiceSessionStore.service(forSessionID: sessionID) else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let aiModel = aiService.catalog().model(
            id: options.aiProcessing.selectedModelID)
        let modelRevision: String?
        do {
            modelRevision = try descriptor.flatMap {
                try speechModelArtifactLocator.installedRevision(for: $0)
            }
        } catch {
            publishDiagnostic(
                "ASR model provenance could not be read; this attempt will record an unknown model revision: \(error.localizedDescription)")
            modelRevision = nil
        }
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
                asrPrompt: options.asrInitialPrompt))
    }

    private func updateDurableState(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String? = nil,
        failureMessage: String?
    ) throws {
        try sessionJobStore.transition(
            sessionID: sessionID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage)
    }

    private func persistFinalResult(_ transcript: String, sessionID: UUID) throws -> UUID? {
        try sessionJobStore.persistFinalResult(transcript, sessionID: sessionID) { [weak self] error in
            self?.publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        let cleanupStarted = withSessionLock { () -> Bool in
            let session = sessionState.snapshot()
            return jobOperationAdmission.beginAudioCleanup(
                canRun: !isRunning(state: session.state)
                    && !isStarting(state: session.state)
                    && activeJobID == nil
                    && activeReprocessJobID == nil)
        }
        guard cleanupStarted else {
            throw JobPersistenceError.invalidData(
                "Audioartefakte können während eines aktiven Diktats nicht bereinigt werden.")
        }
        defer { withSessionLock { jobOperationAdmission.finishAudioCleanup() } }
        return try jobMaintenanceStore.cleanupOrphanedAudioArtifacts()
    }

    func deleteHistoryJob(id: UUID) throws {
        let reservationGranted = withSessionLock { () -> Bool in
            jobOperationAdmission.reserveDeletion(
                jobID: id,
                activeJobID: activeJobID,
                activeReprocessJobID: activeReprocessJobID)
        }
        guard reservationGranted else {
            throw JobPersistenceError.invalidData(
                "Das Diktat wird gerade verarbeitet oder gelöscht und kann deshalb nicht gelöscht werden.")
        }
        defer { withSessionLock { jobOperationAdmission.releaseDeletion(jobID: id) } }
        try jobMaintenanceStore.deleteHistoryJob(id: id)
    }

    func makeReprocessingController() -> DictationReprocessingController {
        DictationReprocessingController(
            coordinator: reprocessingCoordinator,
            admit: { jobID in
                self.startReprocessingIfAllowed(jobID: jobID)
            })
    }

    private func startReprocessingIfAllowed(jobID: UUID) -> Task<Void, Error>? {
        let task = withSessionLock { () -> Task<Void, Error>? in
            let session = sessionState.snapshot()
            guard jobOperationAdmission.canStartReprocessing(
                jobID: jobID,
                activeJobID: activeJobID,
                activeReprocessJobID: activeReprocessJobID,
                runtimeIsBusy: isStarting(state: session.state) || isRunning(state: session.state))
            else {
                return nil
            }
            return reprocessingCoordinator.start(jobID: jobID)
        }
        return task
    }

    func applyAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        jobMaintenanceStore.setAudioRetentionPolicy(policy)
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
        try jobMaintenanceStore.cleanupCompletedAudioJournals(policy: policy, now: now)
    }

    private func discardDurableJob(sessionID: UUID) throws {
        try sessionJobStore.discardActiveJob(sessionID: sessionID) { [weak self] error in
            self?.publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    private func handleAudioJournalFailure(
        _ error: Error, jobID: UUID, sessionID: UUID
    ) {
        publishDiagnostic("Audiojournal fehlgeschlagen: \(error.localizedDescription)")
        Task { [weak self] in
            await self?.abortSession(
                reason: "Audiojournal fehlgeschlagen: \(error.localizedDescription)",
                requiredActiveSession: sessionID)
        }
    }

    private func flushAudioJournalBuffer() throws {
        try audioJournalStore.flushAudioJournalBuffer()
    }

    private func finishJournalAndClearSession(sessionID: UUID) {
        audioJournalStore.finishAndClearSession(sessionID: sessionID) { [weak self] error in
            self?.publishDiagnostic("Audiojournal konnte nicht geschlossen werden: \(error.localizedDescription)")
        }
    }

    private func ensureStartTaskActive(sessionID: UUID) throws {
        try Task.checkCancellation()
        guard sessionState.acceptsStartTask(sessionID: sessionID) else {
            throw CancellationError()
        }
    }

    /// The hotkey cancellation path stays synchronous; app termination must await an async drain entry point.
    private func waitForJournalFinish() async {
        await audioJournalStore.waitForJournalFinish()
    }

    @discardableResult
    private func handleSessionEvent(_ event: SessionEvent) -> SessionEventDisposition {
        sessionState.handle(event)
    }

    @discardableResult
    private func handleSessionEvent(_ event: SessionEvent, forSessionID sessionID: UUID) -> SessionEventDisposition {
        withSessionLock {
            sessionState.handle(event, forSessionID: sessionID)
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
        publishDebug("runtime.prepare.begin")
        let statusGeneration = sessionStatusCoordinator.currentGeneration()
        Task { [weak self] in
            guard let self else { return }
            await self.cancelRuntimeUnloadTaskAndWait()
            do {
                _ = try await self.speechEngineConfigurationCoordinator.prepareInstalledRuntime()
            } catch {
                self.publishStatus(.error, ifSessionStatusGenerationIs: statusGeneration)
                self.publishDiagnostic("ASR init failed: \(error.localizedDescription)")
                self.publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
            }
        }
    }

    func prepareRuntimeIfModelAvailable() {
        publishDebug("runtime.prepare.begin")
        let statusGeneration = sessionStatusCoordinator.currentGeneration()
        Task { [weak self] in
            guard let self else { return }
            await self.cancelRuntimeUnloadTaskAndWait()
            await self.prepareRuntimeIfModelAvailable(statusGeneration: statusGeneration)
        }
    }

    private func prepareRuntimeIfModelAvailable(statusGeneration: UInt64) async {
        do {
            let runtime = try await speechEngineConfigurationCoordinator.prepareInstalledRuntime()
            let preparationState = withSessionLock {
                let session = sessionState.snapshot()
                return (
                    isPrepared: runtimePrepared,
                    isPreparing: speechEngineConfigurationCoordinator.snapshot().isPreparing,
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
            let isStillIdle = withSessionLock {
                let session = sessionState.snapshot()
                return !isRunning(state: session.state) && !isStarting(state: session.state)
            }
            guard isStillIdle else { return }
            try await speechEngineConfigurationCoordinator.prepare(
                modelAt: bootstrapModel,
                config: bootstrapConfig,
                runtime: .whisperCpp,
                sessionID: nil,
                isSessionCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.withSessionLock {
                        let session = self.sessionState.snapshot()
                        return !self.isRunning(state: session.state)
                            && !self.isStarting(state: session.state)
                    }
                },
                onEvent: speechRuntimeEventHandler())
            publishDiagnostic("ASR runtime ready (standard model loaded).")
            publishDebug("runtime.prepare.ready model=\(bootstrapModel.lastPathComponent)")
            scheduleRuntimeUnloadIfNeeded()
        } catch is CancellationError {
            return
        } catch {
            publishStatus(.error, ifSessionStatusGenerationIs: statusGeneration)
            publishDiagnostic("ASR init failed: \(error.localizedDescription)")
            publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
        }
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

    func toggle(options: DictationStartOptions) async {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                sessionID: session.sessionID,
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state))
        }

        if snapshot.isStarting {
            guard let sessionID = snapshot.sessionID else { return }
            guard await cancelActiveSession(sessionID: sessionID) else {
                publishDiagnostic("Der Diktatabschluss läuft bereits.")
                return
            }
            publishStatus(.idle, forSessionID: sessionID)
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

        await start(options: options)
    }

    func cancel() async {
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
        guard await cancelActiveSession(sessionID: sessionID) else {
            publishDiagnostic("Der Diktatabschluss läuft bereits.")
            return
        }
        publishStatus(.idle, forSessionID: sessionID)
        publishDiagnostic("Diktat wurde abgebrochen.")
        publishDebug("dictation.cancel.completed")
    }

    func finishDictationAndPrepareForTermination() async {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state),
                sessionID: session.sessionID)
        }
        if snapshot.isRunning {
            if let sessionID = snapshot.sessionID {
                await stop(sessionID: sessionID)
            }
        } else if snapshot.isStarting {
            if let sessionID = snapshot.sessionID {
                _ = await cancelActiveSession(sessionID: sessionID)
            }
            if let sessionID = snapshot.sessionID {
                await sessionLifecycleCoordinator.waitForStartTask(for: sessionID)
            }
        }
        await sessionCleanupGate.waitUntilInactive()
        await waitForJournalFinish()
    }

    func saveDictationAndPrepareForTermination() async {
        let snapshot = withSessionLock {
            let session = sessionState.snapshot()
            return (
                isStarting: isStarting(state: session.state),
                isRunning: isRunning(state: session.state),
                sessionID: session.sessionID)
        }
        if snapshot.isStarting || snapshot.isRunning {
            if let sessionID = snapshot.sessionID {
                _ = await cancelActiveSession(sessionID: sessionID)
            }
            if let sessionID = snapshot.sessionID {
                await sessionLifecycleCoordinator.waitForStartTask(for: sessionID)
            }
        }
        await sessionCleanupGate.waitUntilInactive()
        await waitForJournalFinish()
    }

    private func cancelActiveSession(sessionID: UUID) async -> Bool {
        await sessionLifecycleCoordinator.cancel(sessionID: sessionID)
    }

    private func makeStartTask(
        sessionID: UUID,
        options: DictationStartOptions,
        reprocessTask: Task<Void, Error>?
    ) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }

            guard !Task.isCancelled,
                  self.sessionState.acceptsStartTask(sessionID: sessionID) else {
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
                  self.sessionState.acceptsStartTask(sessionID: sessionID) else {
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            let micGranted = await requestMicrophonePermission()
            guard !Task.isCancelled,
                  self.sessionState.acceptsStartTask(sessionID: sessionID) else {
                finishJournalAndClearSession(sessionID: sessionID)
                return
            }
            publishPermissionInteractionFinished()
            self.publishDebug("permissions.microphone granted=\(micGranted)")
            guard micGranted else {
                guard handleSessionEvent(
                    .permissionChanged(sessionID: sessionID, granted: false),
                    forSessionID: sessionID) == .applied else { return }
                publishStatus(.error, forSessionID: sessionID)
                publishDiagnostic(
                    DictationRuntimeError.microphonePermissionDenied.localizedDescription)
                await cleanupSession(sessionID: sessionID)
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
                    let targetBound = withSessionLock { () -> Bool in
                        guard self.sessionState.snapshot().sessionID == sessionID else { return false }
                        self.liveTextDeliveryState.setTarget(lockedTarget, waiting: lockedTarget == nil)
                        let sessionSnapshot = self.sessionState.snapshot()
                        let bindingID = lockedTarget == nil
                            ? nil : (sessionSnapshot.targetBindingID ?? UUID())
                        guard self.sessionState.handle(
                            .targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID)) == .applied
                        else {
                            self.liveTextDeliveryState.setTarget(nil, waiting: false)
                            return false
                        }
                        return true
                    }
                    guard targetBound else { throw CancellationError() }
                    if lockedTarget == nil {
                        publishDiagnostic(
                            "Kein Textfeld aktiv. Das Diktat startet trotzdem und wartet auf ein fokussiertes Ziel."
                        )
                        schedulePendingStreamingInsertionIfNeeded()
                    }
                } else {
                    let targetCleared = withSessionLock { () -> Bool in
                        guard self.sessionState.snapshot().sessionID == sessionID else { return false }
                        guard self.sessionState.handle(
                            .targetAvailabilityChanged(sessionID: sessionID, bindingID: nil)) == .applied
                        else { return false }
                        self.liveTextDeliveryState.setTarget(nil, waiting: false)
                        return true
                    }
                    guard targetCleared else { throw CancellationError() }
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
                    self.mediaPlaybackService.resetPausedPlayers()
                    self.liveTextDeliveryState.setLatestPreview("")
                    self.audioProcessingCoordinator.reset()
                    self.liveTranscriptUpdateCoordinator.configure(
                        generation: self.liveInsertionGeneration,
                        stabilizer: self.speechRuntimeConfigurationResolver
                            .makeStreamingCommitStabilizer(for: options, runtimeMode: effectiveMode))
                    self.snippetMatcher = DefaultSnippetMatcher(rules: options.snippetRules)
                }

                try ensureStartTaskActive(sessionID: sessionID)
                try await sessionStartCoordinator.start(
                    sessionID: sessionID,
                    options: options,
                    runtimeMode: effectiveMode)
                publishDebug(
                    "dictation.start.ready effectiveMode=\(effectiveMode == .streaming ? "streaming" : "finalize")"
                )

                let recordingStarted = withSessionLock { () -> Bool in
                    guard self.sessionState.snapshot().sessionID == sessionID else { return false }
                    return self.sessionState.handle(.recordingStarted(sessionID: sessionID)) == .applied
                }
                guard recordingStarted else { throw CancellationError() }
                publishSessionActivity(true)
                publishStatus(.recording, forSessionID: sessionID)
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
                await cleanupSession(sessionID: sessionID)
                finishJournalAndClearSession(sessionID: sessionID)
            } catch {
                await abortSession(
                    reason: "Start failed: \(error.localizedDescription)",
                    requiredActiveSession: sessionID)
            }
        }
    }

    func start(options: DictationStartOptions) async {
        publishDebug(
            "dictation.start.requested mode=\(options.mode == .streaming ? "streaming" : "finalize") language=\(options.language.rawValue) translation=\(options.translationOutput.rawValue) performance=\(options.performance.rawValue)"
        )
        await cancelRuntimeUnloadTaskAndWait()
        let startDecision = withSessionLock { () -> (String?, UUID?, Task<Void, Error>?, Task<Void, Never>?) in
            let sessionSnapshot = sessionState.snapshot()
            if jobOperationAdmission.isAudioCleanupInProgress || sessionCleanupGate.isActive || abortInProgress {
                return ("Die lokale Wiederherstellung wird noch vorbereitet. Bitte kurz warten.", nil, nil, nil)
            }
            if isRunning(state: sessionSnapshot.state) {
                return (DictationRuntimeError.alreadyRunning.localizedDescription, nil, nil, nil)
            }
            if isStarting(state: sessionSnapshot.state) {
                return ("Diktat startet bereits.", nil, nil, nil)
            }
            let sessionID = UUID()
            let mode: SessionMode = options.mode == .streaming ? .streamingInsert : .finalizeInsert
            guard aiProcessingServiceSessionStore.beginSession(id: sessionID) else {
                return ("Eine vorherige AI-Verarbeitungssitzung wird noch abgeschlossen.", nil, nil, nil)
            }
            guard sessionState.handle(.startRequested(sessionID: sessionID, mode: mode)) == .applied else {
                _ = aiProcessingServiceSessionStore.endSession(id: sessionID)
                return ("Diktat kann aufgrund eines ungültigen Sitzungszustands nicht gestartet werden.", nil, nil, nil)
            }
            invalidateASRCallbacks()
            sessionStatusCoordinator.begin(sessionID: sessionID)
            let reprocessTask = activeReprocessTask
            let startTask = makeStartTask(
                sessionID: sessionID,
                options: options,
                reprocessTask: reprocessTask)
            return (nil, sessionID, reprocessTask, startTask)
        }

        if let startPermissionMessage = startDecision.0 {
            publishDiagnostic(startPermissionMessage)
            return
        }

        guard let sessionID = startDecision.1, let startTask = startDecision.3 else { return }
        await sessionLifecycleCoordinator.registerStartTask(startTask, for: sessionID)
        startDecision.2?.cancel()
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

        publishDebug("dictation.stop.begin")
        guard handleSessionEvent(.stopRequested(sessionID: sessionID), forSessionID: sessionID) == .applied else { return }
        await sessionStopCoordinator.stop(sessionID: sessionID)
    }

    private func ensureSessionActive(_ sessionID: UUID) throws {
        let state = withSessionLock { () -> SessionState? in
            let snapshot = sessionState.snapshot()
            guard snapshot.sessionID == sessionID else { return nil }
            return snapshot.state
        }
        guard let state else { throw CancellationError() }
        if state == .cancelled { throw CancellationError() }
        guard state.allowsFinalizationWork else {
            throw DictationRuntimeError.sessionFinalizationInterrupted
        }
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
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            )
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Systemdialog für Bedienungshilfen anzeigen (ohne eine Diktatsitzung zu starten).
    func promptAccessibilityTrustFromUser() {
        _ = requestAccessibilityPermission(promptIfNeeded: true)
    }

    func setAIProcessingService(_ service: AIProcessingService) {
        aiProcessingServiceSessionStore.updateConfiguredService(service)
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
                speechActivityDetected: audioProcessingCoordinator.activitySnapshot().isSpeechDetected,
                hasLockedTarget: liveTextDeliveryState.snapshot().target != nil)
        }
        guard let runtimeSnapshot else { return }
        // Ohne gesichertes Textziel: RMS-Gate, sonst „Warten auf Ziel“ nur durch echten Sprachbeginn auslösen.
        // Mit Ziel: Partials sofort einfügen (sonst wirken leise Anfänge/Fernfeld-Mikros hackelig oder leer).
        guard LiveTranscriptAdmissionPolicy.shouldAcceptPartial(
            hasLockedTarget: runtimeSnapshot.hasLockedTarget,
            speechActivityDetected: runtimeSnapshot.speechActivityDetected) else {
            return
        }
        guard let preparedPartial = liveTranscriptUpdateCoordinator.prepare(partial) else { return }

        insertionQueue.async { [weak self] in
            guard let self else { return }
            let request = self.withSessionLock { () -> LiveInsertionRequest? in
                let current = self.sessionState.snapshot()
                guard current.sessionID == sessionID,
                      self.liveInsertionGeneration == runtimeSnapshot.generation,
                      self.isRunning(state: current.state),
                      self.runningMode(current.mode) == .streaming
                else { return nil }
                return self.liveTranscriptUpdateCoordinator.makeRequest(
                    from: preparedPartial,
                    generation: runtimeSnapshot.generation,
                    locale: self.runningLocale,
                    applySnippets: { text, locale in
                        self.applySnippetsToFinalText(text, locale: locale)
                    },
                    applyStableCommit: { stable in
                        self.sessionState.handle(
                            .stableCommit(
                                sessionID: sessionID,
                                committedPrefix: stable.committedPrefix,
                                tail: stable.tail)) == .applied
                    })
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
            currentTarget: withSessionLock { liveTextDeliveryState.snapshot().target },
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
        let activeStreamingTarget = withSessionLock {
            self.liveTextDeliveryState.snapshot().target
        }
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
                    self.liveTextDeliveryState.setWaiting(value)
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
        let sessionID = withSessionLock { () -> UUID? in
            let session = sessionState.snapshot()
            guard isRunning(state: session.state),
                  liveTextDeliveryState.snapshot().isWaitingForTarget,
                  runningMode(session.mode) == .streaming,
                  let sessionID = session.sessionID
            else {
                return nil
            }
            return sessionID
        }
        guard let sessionID else { return }
        pendingStreamingInsertionCoordinator.schedule(
            sessionID: sessionID,
            pollNanoseconds: pendingInsertionPollNanoseconds,
            shouldContinue: { [weak self] expectedSessionID in
                guard let self else { return false }
                return self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    return session.sessionID == expectedSessionID
                        && self.isRunning(state: session.state)
                        && self.liveTextDeliveryState.snapshot().isWaitingForTarget
                        && self.runningMode(session.mode) == .streaming
                }
            },
            retry: { [weak self] expectedSessionID in
                await self?.retryPendingStreamingInsertion(sessionID: expectedSessionID)
            })
    }

    private func retryPendingStreamingInsertion(sessionID: UUID) async {
        await withCheckedContinuation { continuation in
            insertionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                let insertionSnapshot = self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    let delivery = self.liveTextDeliveryState.snapshot()
                    return (
                        sessionID: session.sessionID,
                        isRunning: self.isRunning(state: session.state),
                        waitingForInsertionTarget: delivery.isWaitingForTarget,
                        latestInsertedPreview: delivery.latestPreview
                    )
                }
                guard insertionSnapshot.isRunning,
                      insertionSnapshot.waitingForInsertionTarget,
                      insertionSnapshot.sessionID == sessionID,
                      !insertionSnapshot.latestInsertedPreview.isEmpty,
                      let resolvedTarget = self.resolveAvailableTextTarget()
                else {
                    continuation.resume()
                    return
                }

                do {
                    var activeTarget = resolvedTarget
                    // Wie `deliverFinalText`: Cmd+V-Fallback für Ziele, die kein zuverlässiges AX-Set liefern
                    _ = try self.replaceInsertedText(
                        insertionSnapshot.latestInsertedPreview, in: activeTarget,
                        allowFallbackPaste: true)
                    activeTarget.insertedLength = insertionSnapshot.latestInsertedPreview.count
                    self.withSessionLock {
                        self.liveTextDeliveryState.setTarget(activeTarget, waiting: false)
                    }
                    self.updateTargetAvailability(activeTarget)
                    self.publishDiagnostic(
                        "Textziel erkannt. Der aktuelle Streaming-Text wird jetzt eingefügt.")
                } catch {
                    // Keep waiting; the target may have changed again.
                }
                continuation.resume()
            }
        }
    }

    private func startAudioCapture(sessionID: UUID) throws {
        try audioIngestionCoordinator.start(sessionID: sessionID)
        publishDebug("audio.capture.started sampleRate=16000 channels=1")
    }

    private func stopAudioCapture() throws {
        try audioIngestionCoordinator.stop()
        publishDebug("audio.capture.stopped")
    }

    private func stopAudioCaptureAndDrain() async throws {
        try await audioIngestionCoordinator.stopAndDrain()
        publishDebug("audio.capture.stopped")
    }

    private func handleRecoverableStreamingInsertionFailure(_ error: Error, patchText: String)
        -> Bool
    {
        guard isRecoverableStreamingInsertionError(error) else {
            return false
        }

        withSessionLock {
            liveTextDeliveryState.setTarget(nil, waiting: true)
            liveTextDeliveryState.setLatestPreview(patchText)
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
        let speechSnapshot = withSessionLock {
            audioProcessingCoordinator.activitySnapshot()
        }
        return finalTranscriptAcceptancePolicy.shouldDiscard(text, speechActivity: speechSnapshot)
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
                self.liveTextDeliveryState.setTarget(
                    updatedTarget,
                    waiting: self.liveTextDeliveryState.snapshot().isWaitingForTarget)
            }
        }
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
                    self.liveTextDeliveryState.setTarget(
                        updatedTarget,
                        waiting: self.liveTextDeliveryState.snapshot().isWaitingForTarget)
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
        adapters.copyTranscriptToClipboard(text)
    }

    private func configureEngine(
        for options: DictationStartOptions,
        runtimeMode: DictationMode,
        sessionID: UUID
    )
        async throws
    {
        try await speechEngineConfigurationCoordinator.configure(
            for: options,
            runtimeMode: runtimeMode,
            sessionID: sessionID)
    }

    private func bindEngineCallbacks(forSessionID sessionID: UUID?) {
        speechEngineConfigurationCoordinator.bindCallbacks(
            sessionID: sessionID,
            onEvent: speechRuntimeEventHandler())
    }

    private func invalidateASRCallbacks() {
        speechEngineConfigurationCoordinator.invalidateCallbacks()
    }

    private func speechRuntimeEventHandler() -> SpeechEngineConfigurationCoordinator.EventHandler {
        { [weak self] event in
            guard let self else { return }
            switch event {
            case .partial(let sessionID, let partial):
                guard self.sessionState.snapshot().sessionID == sessionID else { return }
                self.handlePartialText(partial, sessionID: sessionID)
            case .failure(let sessionID, let error):
                Task { [weak self] in
                    await self?.abortSession(
                        reason: "Live transcription failed: \(error.localizedDescription)",
                        requiredActiveSession: sessionID)
                }
            case .diagnostic(_, let diagnostic):
                self.publishDebug(diagnostic)
            }
        }
    }

    func releaseModelBeforeRemoval(modelID: String) throws {
        guard !speechEngineConfigurationCoordinator.snapshot().isPreparing else {
            throw ASREngineError.backendUnavailable(
                "Wait for speech model preparation to finish before removing it.")
        }
        guard speechEngineConfigurationCoordinator.loadedModelID() == modelID else { return }
        let session = sessionState.snapshot()
        cancelRuntimeUnloadTask()
        try speechEngineConfigurationCoordinator.releaseModelBeforeRemoval(
            modelID: modelID,
            sessionIsActive: isRunning(state: session.state) || isStarting(state: session.state))
        bindEngineCallbacks(forSessionID: nil)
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
        if !liveAIResilienceCoordinator.shouldAttemptLiveProcessing(at: Date()) {
            return LiveInsertionResult(
                generation: liveRequest.generation,
                sequence: liveRequest.sequence,
                text: liveRequest.text)
        }

        let (locale, configuration, context, dictionaryTerms, processingService) = withSessionLock {
            (
                runningLocale,
                currentOptions?.aiProcessing
                    ?? AIProcessingConfiguration(enabled: false, selectedModelID: nil),
                currentOptions?.liveContextText,
                currentOptions?.dictionaryTerms ?? [],
                sessionState.snapshot().sessionID.flatMap {
                    aiProcessingServiceSessionStore.service(forSessionID: $0)
                })
        }
        guard let processingService else {
            if isLiveInsertionGenerationCurrent(liveRequest.generation) {
                publishDiagnostic("AI-Verarbeitungssnapshot für die aktive Session fehlt.")
            }
            return LiveInsertionResult(
                generation: liveRequest.generation,
                sequence: liveRequest.sequence,
                text: liveRequest.text)
        }
        let outcome = await LiveTextPipeline().process(
            text: liveRequest.text,
            locale: locale,
            aiService: processingService,
            configuration: configuration,
            context: context,
            dictionaryTerms: dictionaryTerms)
        guard isLiveInsertionGenerationCurrent(liveRequest.generation) else {
            return LiveInsertionResult(
                generation: liveRequest.generation,
                sequence: liveRequest.sequence,
                text: liveRequest.text)
        }
        liveAIResilienceCoordinator.recordLiveOutcome(outcome, at: Date())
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
                        && self.liveTranscriptUpdateCoordinator.currentVersion?.accepts(result) == true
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
        let deliverySnapshot = withSessionLock { liveTextDeliveryState.snapshot() }
        var target = deliverySnapshot.target
        guard !patchText.isEmpty else { return }

        if target == nil {
            if let resolvedTarget = resolveAvailableTextTarget() {
                target = resolvedTarget
            } else {
                withSessionLock {
                    liveTextDeliveryState.setTarget(nil, waiting: true)
                    liveTextDeliveryState.setLatestPreview(patchText)
                }
                publishTranscript(patchText)
                schedulePendingStreamingInsertionIfNeeded()
                return
            }
        }

        let maximumMutableCharacterCount = withSessionLock {
            currentOptions?.liveRewriteScope.maximumMutableCharacterCount ?? 72
        }
        let preservePrefixLength = deliverySnapshot.target == nil
            ? 0
            : streamingTextInsertionService.streamingPreservedPrefixLength(
                previousText: deliverySnapshot.latestPreview,
                newText: patchText,
                maximumMutableCharacterCount: maximumMutableCharacterCount
            )

        if patchText == deliverySnapshot.latestPreview, deliverySnapshot.target != nil { return }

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
                liveTextDeliveryState.setTarget(activeTarget, waiting: false)
                liveTextDeliveryState.setLatestPreview(patchText)
            }
            updateTargetAvailability(activeTarget)
            publishTranscript(patchText)
        } catch {
            withSessionLock { liveTextDeliveryState.setTarget(nil, waiting: true) }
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
                        liveTextDeliveryState.setTarget(reboundTarget, waiting: false)
                        liveTextDeliveryState.setLatestPreview(patchText)
                    }
                    updateTargetAvailability(reboundTarget)
                    publishTranscript(patchText)
                } else {
                    withSessionLock {
                        liveTextDeliveryState.setTarget(nil, waiting: true)
                        liveTextDeliveryState.setLatestPreview(patchText)
                    }
                    publishTranscript(patchText)
                    schedulePendingStreamingInsertionIfNeeded()
                }
            } catch {
                if handleRecoverableStreamingInsertionFailure(error, patchText: patchText) { return }
                Task { [weak self] in
                    await self?.abortSession(reason: "Streaming insert failed: \(error.localizedDescription)")
                }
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

    private func waitForInsertionQueue() async {
        guard DispatchQueue.getSpecific(key: insertionQueueKey) != true else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            insertionQueue.async {
                continuation.resume()
            }
        }
    }

    private func waitForProcessingQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            processQueue.async {
                continuation.resume()
            }
        }
    }

    private func isLiveInsertionGenerationCurrent(_ generation: UInt64) -> Bool {
        withSessionLock { liveInsertionGeneration == generation }
    }

    private func invalidateLiveInsertionTasks() {
        let generation = withSessionLock { () -> UInt64 in
            liveInsertionGeneration += 1
            liveTranscriptUpdateCoordinator.invalidate(to: liveInsertionGeneration)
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
                    let shouldEmit = liveAIResilienceCoordinator
                        .shouldEmitLiveFailureDiagnostic(message: message, at: Date())
                    guard shouldEmit else { return }
                }
                publishDiagnostic(message)
            }
        default:
            break
        }
    }

    @discardableResult
    private func cleanupSession(sessionID: UUID) async -> Bool {
        let claimed = withSessionLock { () -> Bool in
            guard sessionState.snapshot().sessionID == sessionID,
                  sessionCleanupGate.claim(sessionID: sessionID) else { return false }
            invalidateASRCallbacks()
            sessionStatusCoordinator.markTerminal(sessionID: sessionID)
            return true
        }
        guard claimed else { return false }
        publishDebug("dictation.cleanup.begin")
        do {
            try stopAudioCapture()
        } catch {
            publishDiagnostic("Audioaufnahme konnte beim Aufräumen nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
        }
        await waitForProcessingQueue()
        _ = sessionCleanupGate.registerJournalFinish(sessionID: sessionID) {
            finishJournalAndClearSession(sessionID: sessionID)
        }
        let generationToInvalidate = withSessionLock { () -> UInt64? in
            guard sessionState.snapshot().sessionID == sessionID else { return nil }
            self.sessionState.reset()
            self.currentOptions = nil
            self.liveTextDeliveryState.reset()
            self.snippetMatcher = nil
            self.liveInsertionGeneration += 1
            self.liveTranscriptUpdateCoordinator.invalidate(to: self.liveInsertionGeneration)
            self.audioProcessingCoordinator.reset()
            self.lastRecoverableInsertDiagnosticAt = nil
            self.accessibilityPermissionGranted = false
            return liveInsertionGeneration
        }
        guard let generationToInvalidate else {
            _ = aiProcessingServiceSessionStore.endSession(id: sessionID)
            _ = sessionCleanupGate.release(sessionID: sessionID)
            return false
        }
        _ = aiProcessingServiceSessionStore.endSession(id: sessionID)
        liveAIResilienceCoordinator.reset()
        Task { _ = await sessionLifecycleCoordinator.cancelStartTask(for: sessionID) }
        pendingStreamingInsertionCoordinator.cancel()
        notifyLiveCoordinatorOfInvalidation(before: generationToInvalidate)
        speechEngineConfigurationCoordinator.currentEngine().resetStreaming()
        mediaPlaybackService.resumePlaybackPausedByCortexa(
            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) })
        liveTranscriptUpdateCoordinator.resetStabilizer()
        publishSessionActivity(false)
        scheduleRuntimeUnloadIfNeeded()
        _ = sessionCleanupGate.release(sessionID: sessionID)
        publishDebug("dictation.cleanup.end")
        return true
    }

    private func scheduleRuntimeUnloadIfNeeded() {
        guard withSessionLock({ runtimePrepared }) else {
            cancelRuntimeUnloadTask()
            return
        }

        let timeout = withSessionLock { voiceModelActiveDuration.seconds }
        runtimeRetentionCoordinator.schedule(
            after: timeout,
            attempt: { [weak self] in
                self?.unloadPreparedRuntimeIfNeeded() ?? .notPrepared
            },
            onRetry: { [weak self] message in
                self?.publishDiagnostic(message)
            },
            onScheduled: { [weak self] timeout in
                self?.publishDebug("runtime.unload.scheduled after=\(Int(timeout))s")
            })
    }

    private func cancelRuntimeUnloadTask() {
        runtimeRetentionCoordinator.cancel()
    }

    private func cancelRuntimeUnloadTaskAndWait() async {
        await runtimeRetentionCoordinator.cancelAndWait()
    }

    private func unloadPreparedRuntimeIfNeeded() -> SpeechRuntimeRetentionOutcome {
        let shouldUnload: Bool? = withSessionLock {
            guard runtimePrepared else { return nil }
            let session = sessionState.snapshot()
            guard !isRunning(state: session.state), !isStarting(state: session.state) else {
                return false
            }
            return true
        }

        guard let shouldUnload else {
            return .notPrepared
        }
        guard shouldUnload else {
            return .deferUntilIdle
        }

        do {
            try speechEngineConfigurationCoordinator.unloadToDefault()
        } catch {
            return .retry("ASR-Modell konnte nicht freigegeben werden: \(error.localizedDescription)")
        }
        bindEngineCallbacks(forSessionID: nil)
        publishDiagnostic(
            "ASR runtime war im Leerlauf zu lange inaktiv und wird beim nächsten Start neu geladen."
        )
        publishDebug("runtime.unload.completed")
        return .unloaded
    }

    private func abortSession(reason: String) async {
        await abortSession(reason: reason, requiredActiveSession: nil)
    }

    private func abortSession(reason: String, requiredActiveSession: UUID?) async {
        await sessionLifecycleCoordinator.abort(
            reason: reason,
            requiredActiveSession: requiredActiveSession)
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

    private func publishStatus(
        _ value: DictationRuntimeStatus,
        ifSessionStatusGenerationIs generation: UInt64
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.sessionStatusCoordinator.isCurrent(generation: generation) else { return }
            self.onStatus?(value)
        }
    }

    private func publishStatus(_ value: DictationRuntimeStatus, forSessionID sessionID: UUID) {
        let generation = sessionStatusCoordinator.recordStatus(value, sessionID: sessionID)
        guard let generation else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.sessionStatusCoordinator.isCurrent(
                      sessionID: sessionID, generation: generation) else { return }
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
