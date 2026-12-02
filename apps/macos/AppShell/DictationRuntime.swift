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
    private let eventHandlerStore = DictationRuntimeEventHandlerStore()

    var onStatus: ((DictationRuntimeStatus) -> Void)? {
        get { eventHandlerStore.onStatus }
        set { eventHandlerStore.onStatus = newValue }
    }

    var onDiagnostic: ((String) -> Void)? {
        get { eventHandlerStore.onDiagnostic }
        set { eventHandlerStore.onDiagnostic = newValue }
    }

    var onDebugEvent: ((String) -> Void)? {
        get { eventHandlerStore.onDebugEvent }
        set { eventHandlerStore.onDebugEvent = newValue }
    }

    var onTranscript: ((String) -> Void)? {
        get { eventHandlerStore.onTranscript }
        set { eventHandlerStore.onTranscript = newValue }
    }

    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)? {
        get { eventHandlerStore.onFinalTranscript }
        set { eventHandlerStore.onFinalTranscript = newValue }
    }

    var onSessionActivityChanged: ((Bool) -> Void)? {
        get { eventHandlerStore.onSessionActivityChanged }
        set { eventHandlerStore.onSessionActivityChanged = newValue }
    }

    /// Mikrofon-/AX-Dialoge oder TCC-Updates: UI soll `authorizationStatus` / AX erneut lesen.
    var onPermissionInteractionFinished: (() -> Void)? {
        get { eventHandlerStore.onPermissionInteractionFinished }
        set { eventHandlerStore.onPermissionInteractionFinished = newValue }
    }

    private let audioProcessingQueue: AudioProcessingQueue
    private let adapters: DictationRuntimeAdapters
    private let insertionQueue = DictationTextInsertionQueue(label: "cortexa.dictation.insert")
    private let capabilityProfiler = CapabilityProfiler()
    private let speechRuntimeConfigurationResolverStore =
        SynchronizedLazyValue<SpeechRuntimeConfigurationResolver>()
    private var speechRuntimeConfigurationResolver: SpeechRuntimeConfigurationResolver {
        speechRuntimeConfigurationResolverStore.value {
            SpeechRuntimeConfigurationResolver(capabilityProfiler: capabilityProfiler)
        }
    }
    private let speechEngineConfigurationCoordinatorStore =
        SynchronizedLazyValue<SpeechEngineConfigurationCoordinator>()
    private var speechEngineConfigurationCoordinator: SpeechEngineConfigurationCoordinator {
        speechEngineConfigurationCoordinatorStore.value {
            SpeechEngineConfigurationCoordinator(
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
        }
    }
    private let speechRuntimePreparationCoordinatorStore =
        SynchronizedLazyValue<SpeechRuntimePreparationCoordinator>()
    private var speechRuntimePreparationCoordinator: SpeechRuntimePreparationCoordinator {
        speechRuntimePreparationCoordinatorStore.value {
            let configurationResolver = speechRuntimeConfigurationResolver
            return SpeechRuntimePreparationCoordinator(
                operations: SpeechRuntimePreparationOperations(
                    cancelPendingUnloadAndWait: { [weak self] in
                        await self?.cancelRuntimeUnloadTaskAndWait()
                    },
                    prepareInstalledRuntime: { [weak self] in
                        guard let self else { throw CancellationError() }
                        return try await self.speechEngineConfigurationCoordinator.prepareInstalledRuntime()
                    },
                    preparationState: { [weak self] in
                        guard let self else {
                            return SpeechRuntimePreparationState(
                                isPrepared: false,
                                isPreparing: false,
                                hasActiveSession: true)
                        }
                        return self.withSessionLock {
                            let session = self.sessionState.snapshot()
                            return SpeechRuntimePreparationState(
                                isPrepared: self.runtimePrepared,
                                isPreparing: self.speechEngineConfigurationCoordinator.snapshot().isPreparing,
                                hasActiveSession: self.isRunning(state: session.state)
                                    || self.isStarting(state: session.state))
                        }
                    },
                    modelExists: { modelURL in
                        FileManager.default.fileExists(atPath: modelURL.path)
                    },
                    makeBootstrapConfiguration: {
                        configurationResolver.bootstrapConfiguration(
                            modelID: LocalVoiceModelCatalog.defaultModelID,
                            threadCount: max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
                    },
                    isSessionIdle: { [weak self] in
                        guard let self else { return false }
                        return self.withSessionLock {
                            let session = self.sessionState.snapshot()
                            return !self.isRunning(state: session.state)
                                && !self.isStarting(state: session.state)
                        }
                    },
                    prepareBootstrapModel: { [weak self] modelURL, configuration, isSessionCurrent in
                        guard let self else { throw CancellationError() }
                        try await self.speechEngineConfigurationCoordinator.prepare(
                            modelAt: modelURL,
                            config: configuration,
                            runtime: .whisperCpp,
                            sessionID: nil,
                            isSessionCurrent: isSessionCurrent,
                            onEvent: self.speechRuntimeEventHandler())
                    },
                    scheduleUnload: { [weak self] in self?.scheduleRuntimeUnloadIfNeeded() },
                    publishErrorStatus: { [weak self] generation in
                        self?.publishStatus(.error, ifSessionStatusGenerationIs: generation)
                    },
                    publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) },
                    publishDebug: { [weak self] message in self?.publishDebug(message) }))
        }
    }
    private let aiProcessingServiceSessionStore = AIProcessingServiceSessionStore(
        initialService: AIProcessingService())
    private let soundFeedbackPlayer = SoundFeedbackPlayer()
    private let sessionLock = NSLock()
    private var activeModelRemovalLeases: [String: UUID] = [:]
    private let sessionStartAdmissionCoordinatorStore =
        SynchronizedLazyValue<DictationSessionStartAdmissionCoordinator>()
    private var sessionStartAdmissionCoordinator: DictationSessionStartAdmissionCoordinator {
        sessionStartAdmissionCoordinatorStore.value {
            DictationSessionStartAdmissionCoordinator(
                sessionLock: sessionLock,
                sessionState: sessionState,
                operations: DictationSessionStartAdmissionOperations(
                    hasBlockingOperation: { [weak self] in
                        guard let self else { return true }
                        return self.jobOperationAdmission.isAudioCleanupInProgress
                            || self.sessionCleanupGate.isActive
                            || self.sessionState.hasAbortAdmission
                    },
                    beginAIProcessingSession: { [weak self] sessionID in
                        self?.aiProcessingServiceSessionStore.beginSession(id: sessionID) ?? false
                    },
                    endAIProcessingSession: { [weak self] sessionID in
                        _ = self?.aiProcessingServiceSessionStore.endSession(id: sessionID)
                    },
                    applyStartRequested: { [weak self] sessionID, mode in
                        self?.sessionState.handle(.startRequested(sessionID: sessionID, mode: mode))
                            ?? .ignoredStaleSession
                    },
                    beginSessionStatus: { [weak self] sessionID in
                        self?.sessionStatusCoordinator.begin(sessionID: sessionID)
                    },
                    currentReprocessingTask: { [weak self] in self?.activeReprocessTask }))
        }
    }
    private let runtimeRetentionCoordinator = SpeechRuntimeRetentionCoordinator(
        sleep: { nanoseconds in try await Task.sleep(nanoseconds: nanoseconds) })
    private let permissionService = RuntimePermissionService()
    private let focusedTextTargetService = FocusedTextTargetService()
    private let streamingTextInsertionService = StreamingTextInsertionService()
    private let finalTranscriptDeliveryService = FinalTranscriptDeliveryService()
    private let textDeliveryAdapterLock = NSLock()
    private var storedTextDeliveryAdapter: DictationTextDeliveryAdapter?
    private var textDeliveryAdapter: DictationTextDeliveryAdapter {
        textDeliveryAdapterLock.lock()
        defer { textDeliveryAdapterLock.unlock() }
        if let storedTextDeliveryAdapter { return storedTextDeliveryAdapter }
        let adapter = DictationTextDeliveryAdapter(
            focusedTargetService: focusedTextTargetService,
            insertionService: streamingTextInsertionService,
            finalDeliveryService: finalTranscriptDeliveryService,
            liveDeliveryCoordinator: liveTextDeliveryCoordinator,
            currentOptions: { [weak self] in
                guard let self else { return nil }
                return self.withSessionLock { self.activeAttempt?.options }
            },
            setWaitingForInsertionTarget: { [weak self] value in
                guard let self else { return }
                self.withSessionLock {
                    self.liveTextDeliveryCoordinator.setWaitingForTarget(value)
                }
            },
            updateLiveTarget: { [weak self] target in
                guard let self else { return }
                self.withSessionLock {
                    self.liveTextDeliveryCoordinator.updateTarget(target)
                }
            },
            copyTranscriptToClipboard: { [weak self] text in
                guard let self else { return }
                self.adapters.copyTranscriptToClipboard(text)
            },
            isAccessibilityTrusted: { AccessibilityTrust.isClientProcessTrusted() },
            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) },
            publishDebug: { [weak self] message in self?.publishDebug(message) })
        storedTextDeliveryAdapter = adapter
        return adapter
    }
    private let textTargetPreparationCoordinatorStore =
        SynchronizedLazyValue<DictationTextTargetPreparationCoordinator>()
    private var textTargetPreparationCoordinator: DictationTextTargetPreparationCoordinator {
        textTargetPreparationCoordinatorStore.value {
            DictationTextTargetPreparationCoordinator(
                operations: DictationTextTargetPreparationOperations(
                    captureFocusedTarget: { [weak self] in
                        guard let self else { return nil }
                        return try? self.captureFocusedTextTarget()
                    },
                    resolveAvailableTarget: { [weak self] in
                        self?.resolveAvailableTextTarget()
                    },
                    bindTarget: { [weak self] target, sessionID in
                        guard let self else { return false }
                        return self.bindTextTarget(target, sessionID: sessionID)
                    },
                    clearTarget: { [weak self] sessionID in
                        guard let self else { return false }
                        return self.clearTextTarget(sessionID: sessionID)
                    },
                    publishDiagnostic: { [weak self] message in
                        self?.publishDiagnostic(message)
                    },
                    schedulePendingTargetRetry: { [weak self] in
                        self?.pendingTargetRetryCoordinator.scheduleIfNeeded()
                    }))
        }
    }
    private let sessionJobStore: any DictationSessionJobStoring
    private let sessionJobOperationsStore =
        SynchronizedLazyValue<DictationRuntimeSessionJobOperations>()
    private var sessionJobOperations: DictationRuntimeSessionJobOperations {
        sessionJobOperationsStore.value {
            DictationRuntimeSessionJobOperations(
                store: sessionJobStore,
                publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) },
                publishDebug: { [weak self] message in self?.publishDebug(message) })
        }
    }
    private let audioJournalStore: any DictationAudioJournalControlling
    let jobMaintenanceStore: any DictationJobMaintenanceStoring
    private let jobMaintenanceCoordinatorLock = NSLock()
    private var storedJobMaintenanceCoordinator: DictationJobMaintenanceCoordinator?
    private var jobMaintenanceCoordinator: DictationJobMaintenanceCoordinator {
        jobMaintenanceCoordinatorLock.lock()
        defer { jobMaintenanceCoordinatorLock.unlock() }
        if let storedJobMaintenanceCoordinator { return storedJobMaintenanceCoordinator }
        let coordinator = DictationJobMaintenanceCoordinator(
            store: jobMaintenanceStore,
            reserveAudioCleanup: { [weak self] in
                guard let self else { return false }
                return self.withSessionLock {
                    let session = self.sessionState.snapshot()
                    return self.jobOperationAdmission.beginAudioCleanup(
                        canRun: !self.isRunning(state: session.state)
                            && !self.isStarting(state: session.state)
                            && self.activeJobID == nil
                            && self.activeReprocessJobID == nil)
                }
            },
            releaseAudioCleanup: { [weak self] in
                guard let self else { return }
                self.withSessionLock { self.jobOperationAdmission.finishAudioCleanup() }
            },
            reserveDeletion: { [weak self] jobID in
                guard let self else { return false }
                return self.withSessionLock {
                    self.jobOperationAdmission.reserveDeletion(
                        jobID: jobID,
                        activeJobID: self.activeJobID,
                        activeReprocessJobID: self.activeReprocessJobID)
                }
            },
            releaseDeletion: { [weak self] jobID in
                guard let self else { return }
                self.withSessionLock { self.jobOperationAdmission.releaseDeletion(jobID: jobID) }
            },
            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) })
        storedJobMaintenanceCoordinator = coordinator
        return coordinator
    }
    private let reprocessingJobStore: any DictationReprocessingJobStoring
    private let audioJournalArtifactAccess: any AudioJournalArtifactAccessing
    private let finalizationJobAccess: any DictationFinalizationJobAccessing
    private let audioCaptureSessionCoordinator: AudioCaptureSessionCoordinator
    private let audioIngestionCoordinatorStore =
        SynchronizedLazyValue<DictationAudioIngestionCoordinator>()
    private var audioIngestionCoordinator: DictationAudioIngestionCoordinator {
        audioIngestionCoordinatorStore.value {
            DictationAudioIngestionCoordinator(
                captureCoordinator: audioCaptureSessionCoordinator,
                audioJournalStore: audioJournalStore,
                audioProcessingCoordinator: audioProcessingCoordinator,
                sessionState: sessionState,
                audioConfigurationProvider: { [weak self] in
                    guard let self else { return AudioProcessingConfiguration() }
                    return self.withSessionLock {
                        self.activeAttempt?.options.audioProcessing ?? AudioProcessingConfiguration()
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
        }
    }
    private var speechModelArtifactLocator: SpeechModelArtifactLocator {
        adapters.speechModelArtifactLocator
    }
    private let bundledWhisperRuntimeCoordinator = BundledWhisperCLIRuntimeCoordinator()
    private let mediaPlaybackService: MediaPlaybackService
    private let finalTranscriptAcceptancePolicy = FinalTranscriptAcceptancePolicy()
    private var jobOperationAdmission = DictationJobOperationAdmission()
    private let sessionCleanupGate = SessionCleanupGate()
    private let durableJobStartGate = DurableDictationJobStartGate()
    private let sessionStatusCoordinator = DictationSessionStatusCoordinator()
    private var activeReprocessJobID: UUID? { reprocessingCoordinator.activeJobID }
    private var activeReprocessTask: Task<Void, Error>? { reprocessingCoordinator.activeTask }
    private var activeJobID: UUID? { sessionJobStore.activeJobIdentity?.jobID }
    private var activeAttemptID: UUID? { sessionJobStore.activeJobIdentity?.attemptID }

    private let audioProcessingCoordinator = DictationAudioProcessingCoordinator()
    private let sessionState = SynchronizedSessionState()
    private var sessionExecutionContext: ActiveDictationSessionContext?
    private var activeAttempt: EffectiveDictationAttempt? {
        sessionExecutionContext?.attempt
    }

    private func executionContext(for sessionID: UUID) -> ActiveDictationSessionContext? {
        guard let sessionExecutionContext,
              sessionExecutionContext.matches(sessionID: sessionID) else {
            return nil
        }
        return sessionExecutionContext
    }

    private let liveTextDeliveryCoordinatorStore = SynchronizedLazyValue<LiveTextDeliveryCoordinator>()
    private var liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator {
        liveTextDeliveryCoordinatorStore.value {
            LiveTextDeliveryCoordinator(insertionService: streamingTextInsertionService)
        }
    }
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
    private let sessionLifecycleCoordinatorStore =
        SynchronizedLazyValue<DictationSessionLifecycleCoordinator>()
    private var sessionLifecycleCoordinator: DictationSessionLifecycleCoordinator {
        sessionLifecycleCoordinatorStore.value {
            DictationSessionLifecycleCoordinator(
                operations: DictationSessionLifecycleOperations(
                    cleanupIsActive: { [weak self] in self?.sessionCleanupGate.isActive ?? false },
                    waitForCleanup: { [weak self] in await self?.sessionCleanupGate.waitUntilInactive() },
                    admitCancellation: { [weak self] sessionID in
                        guard let self else { return false }
                        return self.withSessionLock {
                            guard self.sessionState.snapshot().sessionID == sessionID,
                                  !self.sessionCleanupGate.isActive,
                                  !self.sessionState.hasAbortAdmission else { return false }
                            return self.sessionState.handle(
                                .cancelRequested(sessionID: sessionID)) == .applied
                        }
                    },
                    waitForDurableJobStart: { [weak self] sessionID in
                        await self?.durableJobStartGate.waitForCompletion(sessionID: sessionID) ?? false
                    },
                    sessionIsCurrent: { [weak self] sessionID in
                        self?.sessionState.snapshot().sessionID == sessionID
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
                    publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) }))
        }
    }
    private let sessionAbortCoordinatorStore =
        SynchronizedLazyValue<DictationSessionAbortCoordinator>()
    private var sessionAbortCoordinator: DictationSessionAbortCoordinator {
        sessionAbortCoordinatorStore.value {
            DictationSessionAbortCoordinator(operations: DictationSessionAbortOperations(
                admitAbort: { [weak self] requiredActiveSession in
                    guard let self else { return nil }
                    return self.withSessionLock { () -> SessionAbortAdmissionToken? in
                        guard !self.sessionState.hasAbortAdmission,
                              !self.sessionCleanupGate.isActive else {
                            return nil
                        }
                        let session = self.sessionState.snapshot()
                        if let requiredActiveSession {
                            guard session.sessionID == requiredActiveSession else { return nil }
                        }
                        guard self.isStarting(state: session.state) || self.isRunning(state: session.state)
                            || self.activeJobID != nil || self.activeAttemptID != nil
                            || self.audioJournalStore.hasActiveJobOrJournal,
                              let sessionID = session.sessionID else { return nil }
                        let condition: SessionAbortAdmissionCondition = requiredActiveSession == nil
                            ? .currentSession
                            : .abortableSession
                        return self.sessionState.reserveAbort(
                            sessionID: sessionID,
                            condition: condition)
                    }
                },
                abortStillOwnsSession: { [weak self] admission in
                    guard let self else { return false }
                    return self.withSessionLock {
                        self.sessionState.abortAdmissionIsCurrent(admission)
                            && !self.sessionCleanupGate.isActive
                    }
                },
                clearAbortAdmission: { [weak self] admission in
                    guard let self else { return }
                    _ = self.withSessionLock {
                        self.sessionState.releaseAbortAdmission(admission)
                    }
                },
                invalidateLiveInsertion: { [weak self] in
                    self?.invalidateLiveInsertionTasks()
                },
                waitForInsertion: { [weak self] in
                    await self?.waitForInsertionQueue()
                },
                currentSoundFeedback: { [weak self] in
                    guard let self else { return nil }
                    return self.withSessionLock { self.activeAttempt?.options.soundFeedback }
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
                cancelSpeech: { [weak self] in
                    self?.speechEngineConfigurationCoordinator.currentEngine().cancelStreaming()
                },
                publishErrorStatus: { [weak self] sessionID in
                    self?.publishStatus(.error, forSessionID: sessionID)
                },
                cleanupSession: { [weak self] sessionID in
                    await self?.cleanupSession(sessionID: sessionID) ?? false
                },
                finishJournal: { [weak self] sessionID in
                    self?.finishJournalAndClearSession(sessionID: sessionID)
                },
                publishDiagnostic: { [weak self] message in
                    self?.publishDiagnostic(message)
                },
                playFailureSound: { [weak self] settings in
                    self?.playSoundFeedback(.failed, settings: settings)
                }))
        }
    }
    private var runtimePrepared: Bool {
        speechEngineConfigurationCoordinator.snapshot().loadedModelPath != nil
    }
    private let liveTranscriptUpdateCoordinator = LiveTranscriptUpdateCoordinator()
    private let liveInsertionLifecycleCoordinatorStore =
        SynchronizedLazyValue<DictationLiveInsertionLifecycleCoordinator>()
    private var liveInsertionLifecycleCoordinator: DictationLiveInsertionLifecycleCoordinator {
        liveInsertionLifecycleCoordinatorStore.value {
            DictationLiveInsertionLifecycleCoordinator(
                transcriptUpdates: liveTranscriptUpdateCoordinator)
        }
    }
    private let dictationLiveTranscriptCoordinatorStore =
        SynchronizedLazyValue<DictationLiveTranscriptCoordinator>()
    private var dictationLiveTranscriptCoordinator: DictationLiveTranscriptCoordinator {
        dictationLiveTranscriptCoordinatorStore.value {
            DictationLiveTranscriptCoordinator(
                sessionLock: sessionLock,
                sessionState: sessionState,
                insertionQueue: insertionQueue,
                transcriptUpdates: liveTranscriptUpdateCoordinator,
                operations: DictationLiveTranscriptOperations(
                    speechActivityDetected: { [weak self] in
                        self?.audioProcessingCoordinator.activitySnapshot().isSpeechDetected ?? false
                    },
                    hasLockedTarget: { [weak self] in
                        self?.liveTextDeliveryCoordinator.state.target != nil
                    },
                    currentGeneration: { [weak self] in
                        self?.liveInsertionLifecycleCoordinator.currentGeneration ?? 0
                    },
                    makeRequest: { [weak self] transcriptUpdates, partial, sessionID, generation in
                        guard let self,
                              let context = self.executionContext(for: sessionID) else { return nil }
                        return transcriptUpdates.makeRequest(
                            from: partial,
                            generation: generation,
                            locale: context.locale,
                            applySnippets: { text, locale in
                                context.snippetMatcher.applyToFinal(text, locale: locale)
                            },
                            applyStableCommit: { stable in
                                self.sessionState.handle(
                                    .stableCommit(
                                        sessionID: sessionID,
                                        committedPrefix: stable.committedPrefix,
                                        tail: stable.tail)) == .applied
                            })
                    },
                    submitRequest: { [weak self] request in
                        guard let self else { return }
                        await self.liveCoordinator().submit(request)
                    }))
        }
    }
    private let dictationLivePatchDeliveryCoordinatorStore =
        SynchronizedLazyValue<DictationLivePatchDeliveryCoordinator>()
    private var dictationLivePatchDeliveryCoordinator: DictationLivePatchDeliveryCoordinator {
        dictationLivePatchDeliveryCoordinatorStore.value {
            DictationLivePatchDeliveryCoordinator(
                insertionQueue: insertionQueue,
                operations: DictationLivePatchDeliveryOperations(
                    currentAdmissionSnapshot: { [weak self] in
                        guard let self else { return nil }
                        return self.withSessionLock {
                            let session = self.sessionState.snapshot()
                            return DictationLivePatchAdmissionSnapshot(
                                generation: self.liveInsertionLifecycleCoordinator.currentGeneration,
                                transcriptVersion: self.liveTranscriptUpdateCoordinator.currentVersion,
                                isRunning: self.isRunning(state: session.state),
                                isStreaming: self.runningMode(session.mode) == .streaming)
                        }
                    },
                    insertPatch: { [weak self] patch in
                        self?.insertLivePatch(patch)
                    }))
        }
    }
    private let textProcessor = DictationTextProcessor()
    private let reprocessingCoordinatorStore = SynchronizedLazyValue<DictationReprocessingCoordinator>()
    private var reprocessingCoordinator: DictationReprocessingCoordinator {
        reprocessingCoordinatorStore.value {
            DictationReprocessingCoordinator(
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
                    self?.processingOutcomeReporter.report(outcome, stage: .final)
                },
                injectedOperation: reprocessingOperation,
                audioTranscriptionOperation: nil)
        }
    }
    private let finalizeAudioCoordinatorStore = SynchronizedLazyValue<FinalizeAudioCoordinator>()
    private var finalizeAudioCoordinator: FinalizeAudioCoordinator {
        finalizeAudioCoordinatorStore.value {
            FinalizeAudioCoordinator(
                jobStore: finalizationJobAccess,
                audioArtifacts: audioJournalArtifactAccess,
                engineProvider: { [weak self] in
                    guard let self else { throw CancellationError() }
                    return self.speechEngineConfigurationCoordinator.currentEngine()
                },
                transcriptionService: JournalFinalTranscriptionService(),
                asrConfigurationProvider: { [weak self] in
                    guard let self else { return nil }
                    return self.withSessionLock { self.activeAttempt?.speechConfiguration.asrConfiguration }
                },
                languageFallbackProvider: { [weak self] in
                    guard let self else { return "auto" }
                    return self.withSessionLock { self.activeAttempt?.options.language.rawValue ?? "auto" }
                },
                sessionValidator: { [weak self] sessionID in
                    guard let self else { throw CancellationError() }
                    try self.ensureSessionActive(sessionID)
                },
                diagnosticPublisher: { [weak self] message in
                    self?.publishDiagnostic(message)
                })
        }
    }
    private let finalTextUseCaseStore = SynchronizedLazyValue<DictationFinalTextUseCase>()
    private var finalTextUseCase: DictationFinalTextUseCase {
        finalTextUseCaseStore.value {
            DictationFinalTextUseCase(
                sessionState: sessionState,
                textPipeline: FinalTextPipeline())
        }
    }
    private let sessionStartCoordinatorStore = SynchronizedLazyValue<DictationSessionStartCoordinator>()
    private var sessionStartCoordinator: DictationSessionStartCoordinator {
        sessionStartCoordinatorStore.value {
            DictationSessionStartCoordinator(
                operations: DictationSessionStartOperations(
                    beginDurableJob: { [weak self] attempt in
                        guard let self else { throw CancellationError() }
                        try self.beginDurableJob(attempt: attempt)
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
        }
    }
    private let sessionCleanupCoordinatorStore = SynchronizedLazyValue<DictationSessionCleanupCoordinator>()
    private var sessionCleanupCoordinator: DictationSessionCleanupCoordinator {
        sessionCleanupCoordinatorStore.value {
            DictationSessionCleanupCoordinator(
                operations: DictationSessionCleanupOperations(
                    claimCleanup: { [weak self] sessionID in
                        guard let self else { return false }
                        return self.withSessionLock {
                            guard self.sessionState.snapshot().sessionID == sessionID,
                                  self.sessionCleanupGate.claim(sessionID: sessionID) else { return false }
                            self.invalidateASRCallbacks()
                            self.sessionStatusCoordinator.markTerminal(sessionID: sessionID)
                            return true
                        }
                    },
                    publishDebug: { [weak self] message in self?.publishDebug(message) },
                    stopAudioCapture: { [weak self] in
                        guard let self else { throw CancellationError() }
                        try self.stopAudioCapture()
                    },
                    waitForProcessingQueue: { [weak self] in await self?.waitForProcessingQueue() },
                    registerJournalFinish: { [weak self] sessionID in
                        guard let self else { return }
                        _ = self.sessionCleanupGate.registerJournalFinish(sessionID: sessionID) {
                            self.finishJournalAndClearSession(sessionID: sessionID)
                        }
                    },
                    resetSessionState: { [weak self] sessionID in
                        guard let self else { return nil }
                        return self.withSessionLock {
                            guard self.sessionState.snapshot().sessionID == sessionID else { return nil }
                            self.sessionState.reset()
                            self.sessionExecutionContext = nil
                            self.liveTextDeliveryCoordinator.reset()
                            let generation = self.liveInsertionLifecycleCoordinator
                                .invalidateTranscriptUpdates()
                            self.audioProcessingCoordinator.reset()
                            return generation
                        }
                    },
                    endAIProcessingSession: { [weak self] sessionID in
                        _ = self?.aiProcessingServiceSessionStore.endSession(id: sessionID)
                    },
                    resetLiveAIResilience: { [weak self] in self?.liveAIResilienceCoordinator.reset() },
                    cancelStartTask: { [weak self] sessionID in
                        guard let self else { return }
                        Task { _ = await self.sessionLifecycleCoordinator.cancelStartTask(for: sessionID) }
                    },
                    cancelPendingStreamingInsertion: { [weak self] in
                        self?.pendingTargetRetryCoordinator.cancel()
                    },
                    invalidateLiveInsertion: { [weak self] generation in
                        self?.notifyLiveCoordinatorOfInvalidation(before: generation)
                    },
                    resetStreamingEngine: { [weak self] in
                        self?.speechEngineConfigurationCoordinator.currentEngine().resetStreaming()
                    },
                    resumePausedPlayback: { [weak self] in
                        guard let self else { return }
                        self.mediaPlaybackService.resumePlaybackPausedByCortexa(
                            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) })
                    },
                    resetTranscriptStabilizer: { [weak self] in
                        self?.liveTranscriptUpdateCoordinator.resetStabilizer()
                    },
                    publishSessionActivity: { [weak self] active in self?.publishSessionActivity(active) },
                    scheduleRuntimeUnload: { [weak self] in self?.scheduleRuntimeUnloadIfNeeded() },
                    releaseCleanup: { [weak self] sessionID in
                        _ = self?.sessionCleanupGate.release(sessionID: sessionID)
                    },
                    publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) }))
        }
    }
    private var sessionStartTaskOperations: DictationSessionStartTaskOperations {
        DictationSessionStartTaskOperations(
            sessionAcceptsStartTask: { [weak self] sessionID in
                self?.sessionState.acceptsStartTask(sessionID: sessionID) ?? false
            },
            waitForJournalFinish: { [weak self] in await self?.waitForJournalFinish() },
            requestMicrophonePermission: { [weak self] in
                await self?.requestMicrophonePermission() ?? false
            },
            finishPermissionInteraction: { [weak self] in self?.publishPermissionInteractionFinished() },
            publishDebug: { [weak self] message in self?.publishDebug(message) },
            publishDiagnostic: { [weak self] message in self?.publishDiagnostic(message) },
            applyMicrophonePermissionDenied: { [weak self] sessionID in
                self?.handleSessionEvent(
                    .permissionChanged(sessionID: sessionID, granted: false),
                    forSessionID: sessionID) == .applied
            },
            publishMicrophonePermissionDeniedStatus: { [weak self] sessionID in
                self?.publishStatus(.error, forSessionID: sessionID)
            },
            requestAccessibilityPermission: { [weak self] requiresDirectInsertion in
                self?.prepareAccessibilityPermission(
                    requiresDirectInsertion: requiresDirectInsertion) ?? false
            },
            prepareSpeechSession: { [weak self] options, sessionID, accessibilityGranted in
                guard let self else { throw CancellationError() }
                return try await self.speechSessionPreparationCoordinator.prepare(
                    options: options,
                    sessionID: sessionID,
                    accessibilityGranted: accessibilityGranted)
            },
            prepareTextTarget: { [weak self] sessionID, options, accessibilityGranted in
                guard let self else { throw CancellationError() }
                try self.prepareTextTarget(
                    sessionID: sessionID,
                    options: options,
                    accessibilityGranted: accessibilityGranted)
            },
            prepareRuntimeSession: { [weak self] attempt in
                guard let self else { throw CancellationError() }
                try self.prepareRuntimeSession(attempt: attempt)
            },
            markRecordingStarted: { [weak self] sessionID in
                self?.markRecordingStarted(sessionID: sessionID) ?? false
            },
            publishRecordingStarted: { [weak self] attempt in
                self?.publishRecordingStarted(attempt: attempt)
            },
            finishJournal: { [weak self] sessionID in
                self?.finishJournalAndClearSession(sessionID: sessionID)
            },
            sessionIsCurrent: { [weak self] sessionID in
                self?.sessionState.snapshot().sessionID == sessionID
            },
            stopAudioCapture: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.stopAudioCapture()
            },
            markInterrupted: { [weak self] sessionID in
                guard let self else { throw CancellationError() }
                try self.updateDurableState(
                    sessionID: sessionID,
                    jobState: .interrupted,
                    attemptState: .interrupted,
                    failureMessage: nil)
            },
            cleanupSession: { [weak self] sessionID in
                await self?.cleanupSession(sessionID: sessionID) ?? false
            },
            abortStart: { [weak self] sessionID, reason in
                await self?.abortSession(reason: reason, requiredActiveSession: sessionID)
            })
    }
    private let speechSessionPreparationCoordinatorStore =
        SynchronizedLazyValue<DictationSpeechSessionPreparationCoordinator>()
    private var speechSessionPreparationCoordinator: DictationSpeechSessionPreparationCoordinator {
        speechSessionPreparationCoordinatorStore.value {
            DictationSpeechSessionPreparationCoordinator(
                configurationResolver: speechRuntimeConfigurationResolver,
                operations: DictationSpeechSessionPreparationOperations(
                    resolveModel: { [weak self] options, sessionID in
                        guard let self else { throw CancellationError() }
                        return try await self.speechEngineConfigurationCoordinator.resolveModel(
                            for: options,
                            sessionID: sessionID)
                    },
                    ensureStartTaskActive: { [weak self] sessionID in
                        guard let self else { throw CancellationError() }
                        try self.ensureStartTaskActive(sessionID: sessionID)
                    },
                    acceptResolvedMode: { [weak self] sessionID, runtimeMode in
                        guard let self else { throw CancellationError() }
                        let mode: SessionMode = runtimeMode == .streaming
                            ? .streamingInsert : .finalizeInsert
                        guard self.handleSessionEvent(
                            .modeResolved(sessionID: sessionID, mode: mode),
                            forSessionID: sessionID) == .applied
                        else {
                            throw CancellationError()
                        }
                    },
                    configureEngine: { [weak self] model, runtimeMode, sessionID in
                        guard let self else { throw CancellationError() }
                        return try await self.configureEngine(
                            resolvedModel: model,
                            runtimeMode: runtimeMode,
                            sessionID: sessionID)
                    },
                    makeAttempt: { [weak self] runtimeMode, sessionID, configuration in
                        guard let self else { throw CancellationError() }
                        return try self.makeEffectiveAttempt(
                            runtimeMode: runtimeMode,
                            sessionID: sessionID,
                            speechConfiguration: configuration)
                    }))
        }
    }
    private let sessionFinalizationCoordinatorStore =
        SynchronizedLazyValue<DictationSessionFinalizationCoordinator>()
    private var sessionFinalizationCoordinator: DictationSessionFinalizationCoordinator {
        sessionFinalizationCoordinatorStore.value {
            DictationSessionFinalizationCoordinator(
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
                            guard let context = self.executionContext(for: sessionID),
                                  let service = self.aiProcessingServiceSessionStore.service(forSessionID: sessionID) else {
                                throw DictationRuntimeError.invalidAudioPipeline
                            }
                            let options = context.attempt.options
                            return DictationFinalTextRequest(
                                fallbackLocale: context.locale,
                                snippetMatcher: context.snippetMatcher,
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
        }
    }
    private let sessionStopCoordinatorStore = SynchronizedLazyValue<DictationSessionStopCoordinator>()
    private var sessionStopCoordinator: DictationSessionStopCoordinator {
        sessionStopCoordinatorStore.value {
            DictationSessionStopCoordinator(
                operations: DictationSessionStopOperations(
                    admitStop: { [weak self] sessionID in
                        guard let self else { return false }
                        return self.handleSessionEvent(
                            .stopRequested(sessionID: sessionID),
                            forSessionID: sessionID) == .applied
                    },
                    publishStopBegin: { [weak self] in
                        self?.publishDebug("dictation.stop.begin")
                    },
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
                            return self.activeAttempt?.options.soundFeedback
                        }
                    },
                    playStoppedSound: { [weak self] settings in
                        self?.playSoundFeedback(.stopped, settings: settings)
                    },
                    emitProcessingDiagnostic: { [weak self] outcome in
                        self?.processingOutcomeReporter.report(outcome, stage: .final)
                    },
                    finalEventMode: { [weak self] sessionID in
                        guard let self else { return .finalize }
                        return self.withSessionLock {
                            guard self.sessionState.snapshot().sessionID == sessionID else {
                                return .finalize
                            }
                            return self.activeAttempt?.runtimeMode ?? .finalize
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
                                text: self.liveTextDeliveryCoordinator.state.latestPreview,
                                languageCode: self.activeAttempt?.options.language.rawValue ?? "auto")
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
        }
    }
    private var voiceModelActiveDuration: VoiceModelActiveDuration = .oneMinute
    private let pendingTargetRetryCoordinatorStore =
        SynchronizedLazyValue<DictationPendingTargetRetryCoordinator>()
    private var pendingTargetRetryCoordinator: DictationPendingTargetRetryCoordinator {
        pendingTargetRetryCoordinatorStore.value {
            DictationPendingTargetRetryCoordinator(
                insertionQueue: insertionQueue,
                liveTextDeliveryCoordinator: liveTextDeliveryCoordinator,
                pollNanoseconds: DictationTextDeliveryAdapter.pendingInsertionPollNanoseconds,
                operations: DictationPendingTargetRetryOperations(
                    currentWaitingStreamingSessionID: { [weak self] in
                        self?.currentWaitingStreamingTargetSessionID()
                    },
                    isWaitingStreamingSessionCurrent: { [weak self] sessionID in
                        self?.isWaitingStreamingTargetSessionCurrent(sessionID) ?? false
                    },
                    makeLiveTextDeliveryOperations: { [weak self] in
                        self?.makeLiveTextDeliveryOperations()
                    }))
        }
    }
    private let liveAIResilienceCoordinator = LiveAIResilienceCoordinator()
    private let processingOutcomeReporterStore =
        SynchronizedLazyValue<DictationProcessingOutcomeReporter>()
    private var processingOutcomeReporter: DictationProcessingOutcomeReporter {
        processingOutcomeReporterStore.value {
            DictationProcessingOutcomeReporter(
                liveAIResilienceCoordinator: liveAIResilienceCoordinator,
                now: { Date() },
                publishDiagnostic: { [weak self] message in
                    self?.publishDiagnostic(message)
                })
        }
    }
    private let liveTextProcessingUseCaseStore = SynchronizedLazyValue<DictationLiveTextUseCase>()
    private var liveTextProcessingUseCase: DictationLiveTextUseCase {
        liveTextProcessingUseCaseStore.value {
            DictationLiveTextUseCase(
                pipeline: LiveTextPipeline(),
                resilienceCoordinator: liveAIResilienceCoordinator,
                now: { Date() },
                isGenerationCurrent: { [weak self] generation in
                    self?.isLiveInsertionGenerationCurrent(generation) ?? false
                },
                inputProvider: { [weak self] generation in
                    guard let self else { return nil }
                    return self.withSessionLock {
                        guard self.liveInsertionLifecycleCoordinator.currentGeneration == generation,
                              let sessionID = self.sessionState.snapshot().sessionID,
                              let context = self.executionContext(for: sessionID),
                              let service = self.aiProcessingServiceSessionStore.service(forSessionID: sessionID)
                        else {
                            return nil
                        }
                        return LiveTextProcessingInput(
                            locale: context.locale,
                            aiService: service,
                            configuration: context.attempt.options.aiProcessing,
                            context: context.attempt.options.liveContextText,
                            dictionaryTerms: context.attempt.options.dictionaryTerms)
                    }
                },
                onMissingInput: { [weak self] in
                    self?.publishDiagnostic("AI-Verarbeitungssnapshot für die aktive Session fehlt.")
                },
                onOutcome: { [weak self] outcome in
                    self?.processingOutcomeReporter.report(outcome, stage: .live)
                })
        }
    }
    private let liveInsertionCoordinatorStore = SynchronizedLazyValue<LiveInsertionCoordinator>()
    private var liveInsertionCoordinator: LiveInsertionCoordinator {
        liveInsertionCoordinatorStore.value {
            LiveInsertionCoordinator(
                process: { [weak self] request in
                    guard let self else {
                        return LiveInsertionResult(
                            generation: request.generation,
                            sequence: request.sequence,
                            text: request.text)
                    }
                    return await self.liveTextProcessingUseCase.process(request)
                },
                deliver: { [weak self] result in
                    guard let self,
                          self.isLiveInsertionGenerationCurrent(result.generation)
                    else { return }
                    await self.enqueueLivePatchInsertion(result)
                })
        }
    }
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
            audioProcessingQueue: infrastructure.audioProcessingQueue,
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
        audioProcessingQueue: AudioProcessingQueue,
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
        self.audioProcessingQueue = audioProcessingQueue
        self.sessionJobStore = sessionJobStore
        self.audioJournalStore = audioJournalStore
        self.jobMaintenanceStore = jobMaintenanceStore
        self.reprocessingJobStore = reprocessingJobStore
        self.audioJournalArtifactAccess = audioJournalArtifactAccess
        self.finalizationJobAccess = finalizationJobAccess
        self.audioCaptureSessionCoordinator = AudioCaptureSessionCoordinator(
            capture: adapters.audioCapture,
            processingQueue: audioProcessingQueue,
            maximumBufferedFrames: 32_000)
        self.mediaPlaybackService = MediaPlaybackService.forCurrentMac()
    }

    private func withSessionLock<T>(_ work: () throws -> T) rethrows -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return try work()
    }

    private func beginDurableJob(
        attempt: EffectiveDictationAttempt
    ) throws {
        try withSessionLock {
            let session = sessionState.snapshot()
            let expectedMode: SessionMode = attempt.runtimeMode == .streaming
                ? .streamingInsert : .finalizeInsert
            guard session.acceptsStartTask(sessionID: attempt.sessionID),
                  session.mode == expectedMode,
                  !sessionCleanupGate.isActive,
                  !sessionState.hasAbortAdmission else { throw CancellationError() }
            guard durableJobStartGate.begin(sessionID: attempt.sessionID) else {
                throw CancellationError()
            }
        }
        defer { durableJobStartGate.finish(sessionID: attempt.sessionID) }
        _ = try sessionJobOperations.begin(
            configuration: attempt.configurationSnapshot,
            runtimeMode: attempt.runtimeMode,
            sessionID: attempt.sessionID,
            onFailure: { [weak self] error, jobID, sessionID in
                self?.handleAudioJournalFailure(error, jobID: jobID, sessionID: sessionID)
            })
    }

    private func makeEffectiveAttempt(
        runtimeMode: DictationMode,
        sessionID: UUID,
        speechConfiguration: SpeechEngineConfigurationResult
    ) throws -> EffectiveDictationAttempt {
        try EffectiveDictationAttemptResolver(
            aiServiceProvider: { [aiProcessingServiceSessionStore] in
                aiProcessingServiceSessionStore.service(forSessionID: $0)
            },
            modelRevisionProvider: { [speechModelArtifactLocator] in
                try speechModelArtifactLocator.installedRevision(for: $0)
            },
            publishDiagnostic: { [weak self] in self?.publishDiagnostic($0) })
        .resolve(
            runtimeMode: runtimeMode,
            sessionID: sessionID,
            speechConfiguration: speechConfiguration
        )
    }

    private func updateDurableState(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String? = nil,
        failureMessage: String?
    ) throws {
        try sessionJobOperations.transition(
            sessionID: sessionID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage)
    }

    private func persistFinalResult(_ transcript: String, sessionID: UUID) throws -> UUID? {
        try sessionJobOperations.persistFinalResult(transcript, sessionID: sessionID)
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        try jobMaintenanceCoordinator.cleanupOrphanedAudioArtifacts()
    }

    func deleteHistoryJob(id: UUID) throws {
        try jobMaintenanceCoordinator.deleteHistoryJob(id: id)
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
        jobMaintenanceCoordinator.applyAudioRetentionPolicy(policy)
    }

    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws {
        try jobMaintenanceCoordinator.cleanupCompletedAudioJournals(policy: policy, now: now)
    }

    private func discardDurableJob(sessionID: UUID) throws {
        try sessionJobOperations.discardActiveJob(sessionID: sessionID)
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
            self?.eventHandlerStore.publishPermissionInteractionFinished()
        }
    }

    func prepareRuntime() {
        publishDebug("runtime.prepare.begin")
        let statusGeneration = sessionStatusCoordinator.currentGeneration()
        Task { [weak self] in
            guard let self else { return }
            await self.speechRuntimePreparationCoordinator.prepareRuntime(
                statusGeneration: statusGeneration)
        }
    }

    func prepareRuntimeIfModelAvailable() {
        publishDebug("runtime.prepare.begin")
        let statusGeneration = sessionStatusCoordinator.currentGeneration()
        Task { [weak self] in
            guard let self else { return }
            await self.speechRuntimePreparationCoordinator.prepareRuntimeIfModelAvailable(
                statusGeneration: statusGeneration)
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
        let decision = withSessionLock {
            SessionCommandPolicy.toggle(for: sessionState.snapshot())
        }

        switch decision {
        case let .cancelStart(sessionID):
            guard await cancelActiveSession(sessionID: sessionID) else {
                publishDiagnostic("Der Diktatabschluss läuft bereits.")
                return
            }
            publishStatus(.idle, forSessionID: sessionID)
            publishDiagnostic("Start wurde abgebrochen.")
        case let .stop(sessionID):
            Task {
                await stop(sessionID: sessionID)
            }
        case .start:
            await start(options: options)
        case .ignore:
            return
        }
    }

    func cancel() async {
        let decision = withSessionLock {
            SessionCommandPolicy.cancel(for: sessionState.snapshot())
        }

        guard case let .cancel(sessionID) = decision else {
            if case .missingSessionID = decision {
                publishDebug("dictation.cancel.begin")
                return
            }
            publishDiagnostic(DictationRuntimeError.notRunning.localizedDescription)
            return
        }

        publishDebug("dictation.cancel.begin")
        guard await cancelActiveSession(sessionID: sessionID) else {
            publishDiagnostic("Der Diktatabschluss läuft bereits.")
            return
        }
        publishStatus(.idle, forSessionID: sessionID)
        publishDiagnostic("Diktat wurde abgebrochen.")
        publishDebug("dictation.cancel.completed")
    }

    func finishDictationAndPrepareForTermination() async {
        let decision = withSessionLock {
            SessionCommandPolicy.finishBeforeTermination(for: sessionState.snapshot())
        }
        await prepareForTermination(decision: decision)
    }

    func saveDictationAndPrepareForTermination() async {
        let decision = withSessionLock {
            SessionCommandPolicy.saveBeforeTermination(for: sessionState.snapshot())
        }
        await prepareForTermination(decision: decision)
    }

    private func prepareForTermination(decision: SessionTerminationDecision) async {
        await DictationSessionTerminationCoordinator(
            operations: DictationSessionTerminationOperations(
                stopActiveSession: { [weak self] sessionID in
                    await self?.stop(sessionID: sessionID)
                },
                cancelSession: { [weak self] sessionID in
                    _ = await self?.cancelActiveSession(sessionID: sessionID)
                },
                waitForStartTask: { [weak self] sessionID in
                    await self?.sessionLifecycleCoordinator.waitForStartTask(for: sessionID)
                },
                waitForCleanup: { [weak self] in
                    await self?.sessionCleanupGate.waitUntilInactive()
                },
                waitForJournalFinish: { [weak self] in
                    await self?.waitForJournalFinish()
                }))
            .prepareForTermination(decision: decision)
    }

    private func cancelActiveSession(sessionID: UUID) async -> Bool {
        await sessionLifecycleCoordinator.cancel(sessionID: sessionID)
    }

    private func prepareAccessibilityPermission(
        requiresDirectInsertion: Bool
    ) -> Bool {
        let granted = requestAccessibilityPermission(promptIfNeeded: false)
        publishDebug(
            "permissions.accessibility granted=\(granted) requiresDirectInsertion=\(requiresDirectInsertion)")
        return granted
    }

    private func prepareTextTarget(
        sessionID: UUID,
        options: DictationStartOptions,
        accessibilityGranted: Bool
    ) throws {
        try textTargetPreparationCoordinator.prepare(
            sessionID: sessionID,
            options: options,
            accessibilityGranted: accessibilityGranted)
    }

    private func bindTextTarget(_ target: LockedTextTarget?, sessionID: UUID) -> Bool {
        withSessionLock {
            guard sessionState.snapshot().sessionID == sessionID else { return false }
            liveTextDeliveryCoordinator.begin(target: target)
            let sessionSnapshot = sessionState.snapshot()
            let bindingID = target == nil ? nil : (sessionSnapshot.targetBindingID ?? UUID())
            guard sessionState.handle(
                .targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID)) == .applied
            else {
                liveTextDeliveryCoordinator.begin(target: nil)
                return false
            }
            return true
        }
    }

    private func clearTextTarget(sessionID: UUID) -> Bool {
        withSessionLock {
            guard sessionState.snapshot().sessionID == sessionID else { return false }
            guard sessionState.handle(
                .targetAvailabilityChanged(sessionID: sessionID, bindingID: nil)) == .applied
            else { return false }
            liveTextDeliveryCoordinator.begin(target: nil)
            liveTextDeliveryCoordinator.setWaitingForTarget(false)
            return true
        }
    }

    private func prepareRuntimeSession(attempt: EffectiveDictationAttempt) throws {
        try withSessionLock {
            guard sessionState.snapshot().sessionID == attempt.sessionID else {
                throw CancellationError()
            }
            let context = ActiveDictationSessionContext(attempt: attempt)
            sessionExecutionContext = context
            mediaPlaybackService.resetPausedPlayers()
            audioProcessingCoordinator.reset()
            liveInsertionLifecycleCoordinator.configureTranscriptUpdates(
                stabilizer: speechRuntimeConfigurationResolver.makeStreamingCommitStabilizer(
                    for: attempt.options,
                    runtimeMode: attempt.runtimeMode))
        }
    }

    private func markRecordingStarted(sessionID: UUID) -> Bool {
        withSessionLock {
            guard sessionState.snapshot().sessionID == sessionID else { return false }
            return sessionState.handle(.recordingStarted(sessionID: sessionID)) == .applied
        }
    }

    private func publishRecordingStarted(attempt: EffectiveDictationAttempt) {
        publishSessionActivity(true)
        publishStatus(.recording, forSessionID: attempt.sessionID)
        playSoundFeedback(.started, settings: attempt.options.soundFeedback)
        let modeText = attempt.runtimeMode == .streaming ? "Streaming Insert" : "Finalize Insert"
        let translationText = attempt.speechConfiguration.asrConfiguration.translationMode == .toEnglish
            ? ", translated to English" : ""
        publishDiagnostic(
            "Recording (\(modeText), \(attempt.options.language.displayName)\(translationText))")
    }

    func start(options: DictationStartOptions) async {
        publishDebug(
            "dictation.start.requested mode=\(options.mode == .streaming ? "streaming" : "finalize") language=\(options.language.rawValue) translation=\(options.translationOutput.rawValue) performance=\(options.performance.rawValue)"
        )
        await cancelRuntimeUnloadTaskAndWait()
        let startAdmission = sessionStartAdmissionCoordinator.admit(options: options)

        guard case let .accepted(sessionID, reprocessingTask) = startAdmission else {
            guard case let .rejected(message) = startAdmission else { return }
            publishDiagnostic(message)
            return
        }

        // Callback invalidation and Task creation can touch other synchronized services. Keep
        // them outside the lock that atomically admits the session state transition.
        invalidateASRCallbacks()
        await sessionLifecycleCoordinator.registerStartTask(for: sessionID) { [weak self] in
            guard let self else { return }
            await self.sessionStartCoordinator.runStartTask(
                sessionID: sessionID,
                options: options,
                reprocessTask: reprocessingTask,
                taskOperations: self.sessionStartTaskOperations)
        }
        reprocessingTask?.cancel()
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
        dictationLiveTranscriptCoordinator.handlePartial(partial, sessionID: sessionID)
    }

    private func requestMicrophonePermission() async -> Bool {
        if let microphonePermissionOperation {
            return await microphonePermissionOperation()
        }
        return await permissionService.requestMicrophonePermission()
    }

    private func requestAccessibilityPermission(promptIfNeeded: Bool) -> Bool {
        adapters.requestAccessibilityPermission(promptIfNeeded)
    }

    private func captureFocusedTextTarget() throws -> LockedTextTarget {
        try textDeliveryAdapter.captureFocusedTextTarget()
    }

    private func resolveAvailableTextTarget() -> LockedTextTarget? {
        textDeliveryAdapter.resolveAvailableTextTarget()
    }

    private func deliverFinalText(_ finalText: String) async -> FinalTranscriptDeliveryOutcome {
        await textDeliveryAdapter.deliverFinalText(finalText)
    }

    private func currentWaitingStreamingTargetSessionID() -> UUID? {
        withSessionLock {
            let session = sessionState.snapshot()
            guard isRunning(state: session.state),
                  liveTextDeliveryCoordinator.state.isWaitingForTarget,
                  session.mode == .streamingInsert,
                  let sessionID = session.sessionID
            else {
                return nil
            }
            return sessionID
        }
    }

    private func isWaitingStreamingTargetSessionCurrent(_ sessionID: UUID) -> Bool {
        withSessionLock {
            let session = sessionState.snapshot()
            return session.sessionID == sessionID
                && isRunning(state: session.state)
                && session.mode == .streamingInsert
                && liveTextDeliveryCoordinator.state.isWaitingForTarget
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

    private func shouldDiscardTranscript(_ text: String) -> Bool {
        let speechSnapshot = withSessionLock {
            audioProcessingCoordinator.activitySnapshot()
        }
        return finalTranscriptAcceptancePolicy.shouldDiscard(text, speechActivity: speechSnapshot)
    }

    private func makeLiveTextDeliveryOperations() -> LiveTextDeliveryOperations {
        LiveTextDeliveryOperations(
            resolveAvailableTarget: { [weak self] in
                self?.resolveAvailableTextTarget()
            },
            insertText: { [weak self] text, target, allowFallbackPaste, preservingPrefixLength in
                guard let self else { throw CancellationError() }
                return try self.textDeliveryAdapter.insertLiveText(
                    text,
                    into: target,
                    allowFallbackPaste: allowFallbackPaste,
                    preservingPrefixLength: preservingPrefixLength)
            },
            updateTargetAvailability: { [weak self] target in
                self?.updateTargetAvailability(target)
            },
            publishTranscript: { [weak self] text in
                self?.publishTranscript(text)
            },
            scheduleRetry: { [weak self] in
                self?.pendingTargetRetryCoordinator.scheduleIfNeeded()
            },
            publishDiagnostic: { [weak self] message in
                self?.publishDiagnostic(message)
            },
            abortSession: { [weak self] reason in
                Task { await self?.abortSession(reason: reason) }
            })
    }

    private func configureEngine(
        resolvedModel: SpeechModelRuntimeResolution,
        runtimeMode: DictationMode,
        sessionID: UUID
    )
        async throws -> SpeechEngineConfigurationResult
    {
        try await speechEngineConfigurationCoordinator.configure(
            resolvedModel: resolvedModel,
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
        let coordinator = DictationASREventCoordinator(
            operations: DictationASREventOperations(
                currentSessionID: { [weak self] in
                    self?.sessionState.snapshot().sessionID
                },
                handlePartial: { [weak self] partial, sessionID in
                    guard let self else { return }
                    self.handlePartialText(partial, sessionID: sessionID)
                },
                abortSession: { [weak self] reason, sessionID in
                    guard let self else { return }
                    await self.abortSession(reason: reason, requiredActiveSession: sessionID)
                },
                publishDiagnostic: { [weak self] diagnostic in
                    guard let self else { return }
                    self.publishDebug(diagnostic)
                }))
        return { event in coordinator.handle(event) }
    }

    func beginModelRemoval(modelID: String) throws -> SpeechModelRemovalLease {
        let lease = try withSessionLock { () throws -> SpeechModelRemovalLease in
            let session = sessionState.snapshot()
            let token = UUID()
            try speechEngineConfigurationCoordinator.reserveModelRemoval(
                modelID: modelID,
                token: token,
                sessionIsActive: isRunning(state: session.state),
                sessionIsStarting: isStarting(state: session.state))
            activeModelRemovalLeases[modelID] = token
            return SpeechModelRemovalLease(modelID: modelID, token: token)
        }

        cancelRuntimeUnloadTask()
        do {
            let releasedLoadedModel = try speechEngineConfigurationCoordinator.releaseModelForRemoval(lease)
            if releasedLoadedModel {
                bindEngineCallbacks(forSessionID: nil)
            }
            return lease
        } catch {
            endModelRemoval(lease)
            throw error
        }
    }

    func endModelRemoval(_ lease: SpeechModelRemovalLease) {
        withSessionLock {
            guard activeModelRemovalLeases[lease.modelID] == lease.token else { return }
            activeModelRemovalLeases.removeValue(forKey: lease.modelID)
            speechEngineConfigurationCoordinator.endModelRemoval(lease)
        }
    }

    private func currentAIProcessingConfiguration() -> AIProcessingConfiguration {
        withSessionLock {
            activeAttempt?.options.aiProcessing
                ?? AIProcessingConfiguration(enabled: false, selectedModelID: nil)
        }
    }

    private func playSoundFeedback(
        _ event: SoundFeedbackEvent, settings: SoundFeedbackConfiguration?
    ) {
        guard let settings, settings.enabled else { return }
        soundFeedbackPlayer.play(event: event, volume: settings.volume)
    }

    private func enqueueLivePatchInsertion(_ result: LiveInsertionResult) async {
        await dictationLivePatchDeliveryCoordinator.deliver(result)
    }

    private func insertLivePatch(_ patchText: String) {
        guard !patchText.isEmpty else { return }
        let maximumMutableCharacterCount = withSessionLock {
            activeAttempt?.options.liveRewriteScope.maximumMutableCharacterCount ?? 72
        }
        liveTextDeliveryCoordinator.insertLivePatch(
            patchText,
            maximumMutableCharacterCount: maximumMutableCharacterCount,
            operations: makeLiveTextDeliveryOperations())
    }

    private func waitForLiveInsertionTasks() async {
        let generation = withSessionLock {
            liveInsertionLifecycleCoordinator.currentGeneration
        }
        await dictationLiveTranscriptCoordinator.currentSubmissionTask()?.value
        await liveCoordinator().waitUntilIdle(generation: generation)
    }

    private func waitForInsertionQueue() async {
        await insertionQueue.waitUntilIdle()
    }

    private func waitForProcessingQueue() async {
        await audioProcessingQueue.waitUntilIdle()
    }

    private func isLiveInsertionGenerationCurrent(_ generation: UInt64) -> Bool {
        withSessionLock {
            liveInsertionLifecycleCoordinator.currentGeneration == generation
        }
    }

    private func invalidateLiveInsertionTasks() {
        let generation = withSessionLock { () -> UInt64 in
            liveInsertionLifecycleCoordinator.invalidateTranscriptUpdates()
        }
        notifyLiveCoordinatorOfInvalidation(before: generation)
    }

    private func liveCoordinator() -> LiveInsertionCoordinator {
        withSessionLock { liveInsertionCoordinator }
    }

    private func notifyLiveCoordinatorOfInvalidation(before generation: UInt64) {
        let coordinator = liveCoordinator()
        _ = liveInsertionLifecycleCoordinator.notifyInsertionCoordinatorAfterUnlock(
            coordinator,
            invalidatedBefore: generation)
    }

    @discardableResult
    private func cleanupSession(sessionID: UUID) async -> Bool {
        await sessionCleanupCoordinator.cleanup(sessionID: sessionID)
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
        await sessionAbortCoordinator.abort(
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
            self.eventHandlerStore.publishStatus(value)
        }
    }

    private func publishStatus(_ value: DictationRuntimeStatus, forSessionID sessionID: UUID) {
        let generation = sessionStatusCoordinator.recordStatus(value, sessionID: sessionID)
        guard let generation else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.sessionStatusCoordinator.isCurrent(
                      sessionID: sessionID, generation: generation) else { return }
            self.eventHandlerStore.publishStatus(value)
        }
    }

    private func publishDiagnostic(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.eventHandlerStore.publishDiagnostic(value)
        }
    }

    private func publishDebug(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.eventHandlerStore.publishDebugEvent(value)
        }
    }

    private func publishTranscript(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.eventHandlerStore.publishTranscript(value)
        }
    }

    private func publishFinalTranscript(_ value: FinalTranscriptEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.eventHandlerStore.publishFinalTranscript(value)
        }
    }

    private func publishSessionActivity(_ isActive: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.eventHandlerStore.publishSessionActivityChanged(isActive)
        }
    }
}
