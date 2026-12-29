import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import JobPersistence
import SQLite3
import XCTest
@testable import AppShellSupport

final class DictationRuntimeLifecycleIntegrationTests: XCTestCase {
    func testCancelDuringCaptureActivationNeverPublishesRecordingState() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-lifecycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = BlockingStartAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { _ in })
        let statuses = LockedRuntimeStatuses()
        runtime.onStatus = { statuses.append($0) }

        await runtime.start(options: Self.startOptions())
        XCTAssertFalse(runtime.isSessionRunning)
        XCTAssertEqual(capture.waitUntilStartBegins(), .success)

        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(statuses.values.contains(.recording))
        XCTAssertFalse(runtime.isSessionRunning)
        XCTAssertTrue(capture.didStop)
        XCTAssertTrue(engine.didCancelStreaming)
    }

    func testDurableJobCreationDoesNotHoldSessionLockAndCancelKeepsCreatedJobRecoverable() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-job-start-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let infrastructure = DictationRuntimeFactory.makeInfrastructure(
            storageRootDirectory: storageRoot)
        let blockingJobStore = BlockingBeginDictationSessionJobStore(
            base: infrastructure.durableJobCoordinator)
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { _ in },
            infrastructure: infrastructure,
            sessionJobStore: blockingJobStore)
        defer { blockingJobStore.allowBeginToFinish() }

        await runtime.start(options: Self.startOptions())
        XCTAssertEqual(blockingJobStore.waitUntilBeginStarts(), .success)

        let competingStartReturned = expectation(description: "A second start reads session state promptly")
        Task.detached { @Sendable in
            await runtime.start(options: Self.startOptions())
            competingStartReturned.fulfill()
        }
        await fulfillment(of: [competingStartReturned], timeout: 1)

        let cancellationStarted = expectation(description: "Cancellation reaches the active start")
        let cancellationFinished = LockedRuntimeFlag()
        runtime.onDebugEvent = { event in
            if event == "dictation.cancel.begin" {
                cancellationStarted.fulfill()
            }
        }
        let cancellationTask = Task.detached { @Sendable in
            await runtime.cancel()
            cancellationFinished.set(true)
        }
        await fulfillment(of: [cancellationStarted], timeout: 1)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertFalse(cancellationFinished.value)

        blockingJobStore.allowBeginToFinish()
        await cancellationTask.value
        await runtime.saveDictationAndPrepareForTermination()

        let recoverable = try runtime.jobMaintenanceStore.loadRecoverableDictations()
        XCTAssertEqual(recoverable.count, 1)
        XCTAssertEqual(recoverable.first?.state, .interrupted)
        XCTAssertFalse(infrastructure.durableJobCoordinator.hasActiveJobOrJournal)
    }

    func testLiveASRFailureCallbackFailsAndCleansUpTheRuntimeSession() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-asr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { _ in })
        let recordingExpectation = expectation(description: "Runtime reaches recording")
        let failureExpectation = expectation(description: "ASR failure reaches runtime")
        runtime.onStatus = { status in
            if status == .recording {
                recordingExpectation.fulfill()
            } else if status == .error {
                failureExpectation.fulfill()
            }
        }

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [recordingExpectation], timeout: 5)
        XCTAssertTrue(runtime.isSessionRunning)
        engine.emitFailure()
        await fulfillment(of: [failureExpectation], timeout: 5)
        await runtime.saveDictationAndPrepareForTermination()

        XCTAssertTrue(capture.didStop)
        XCTAssertTrue(engine.didCancelStreaming)
        let failedJob = try XCTUnwrap(runtime.jobMaintenanceStore.loadRecoverableDictations().first)
        XCTAssertEqual(failedJob.state, .failed)
        XCTAssertTrue(failedJob.failureMessage?.contains("Live transcription failed") == true)
    }

    func testLateAudioJournalFailureFromPriorSessionDoesNotAbortCurrentSession() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-stale-journal-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let infrastructure = DictationRuntimeFactory.makeInfrastructure(storageRootDirectory: storageRoot)
        let sessionJobStore = CapturingAudioJournalFailureSessionJobStore(
            base: infrastructure.durableJobCoordinator)
        let capture = ImmediateAudioCapture()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: RuntimeLifecycleTestEngine(),
            copyTranscriptToClipboard: { _ in },
            infrastructure: infrastructure,
            sessionJobStore: sessionJobStore)
        let firstRecording = expectation(description: "First session reaches recording")
        let secondRecording = expectation(description: "Second session reaches recording")
        let statuses = LockedRuntimeStatuses()
        runtime.onStatus = { status in
            statuses.append(status)
            if status == .recording {
                if statuses.values.filter({ $0 == .recording }).count == 1 {
                    firstRecording.fulfill()
                } else if statuses.values.filter({ $0 == .recording }).count == 2 {
                    secondRecording.fulfill()
                }
            }
        }

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [firstRecording], timeout: 5)
        let firstIdentity = try XCTUnwrap(sessionJobStore.activeJobIdentity)

        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        XCTAssertFalse(infrastructure.durableJobCoordinator.hasActiveJobOrJournal)

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [secondRecording], timeout: 5)
        let secondIdentity = try XCTUnwrap(sessionJobStore.activeJobIdentity)
        XCTAssertNotEqual(secondIdentity.sessionID, firstIdentity.sessionID)

        try sessionJobStore.emitFailure(
            forSessionID: firstIdentity.sessionID,
            error: NSError(domain: "DelayedAudioJournalFailure", code: 1))
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(runtime.isSessionRunning)
        XCTAssertEqual(sessionJobStore.activeJobIdentity?.sessionID, secondIdentity.sessionID)
        XCTAssertFalse(statuses.values.contains(.error))

        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        XCTAssertFalse(infrastructure.durableJobCoordinator.hasActiveJobOrJournal)
    }

    func testJournalCheckpointFailureStopsCaptureAndPreservesOnlyConfirmedAudioForRetry() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-checkpoint-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: storageRoot))
        try installCheckpointFailureTrigger(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: storageRoot))

        let infrastructure = DictationRuntimeFactory.makeInfrastructure(storageRootDirectory: storageRoot)
        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { _ in },
            infrastructure: infrastructure,
            sessionJobStore: infrastructure.durableJobCoordinator)
        let firstRecording = expectation(description: "Runtime reaches recording for the failed attempt")
        let journalFailure = expectation(description: "Checkpoint persistence failure reaches runtime error status")
        let retryRecording = expectation(description: "Runtime can start a new session after journal failure")
        let observations = LockedCheckpointFailureObservations()
        runtime.onStatus = { status in
            if status == .recording {
                let recordingCount = observations.incrementRecordingCount()
                if recordingCount == 1 { firstRecording.fulfill() }
                if recordingCount == 2 { retryRecording.fulfill() }
            } else if status == .error {
                journalFailure.fulfill()
            }
        }
        runtime.onDiagnostic = { observations.appendDiagnostic($0) }

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [firstRecording], timeout: 5)
        let activeIdentity = try XCTUnwrap(infrastructure.durableJobCoordinator.activeJobIdentity)

        capture.emit(AudioChunk(
            pcm16kMonoFloat: Array(repeating: 0.25, count: 16_000),
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: 16_000))
        try await waitForCheckpoint(
            attemptID: activeIdentity.attemptID,
            sampleOffset: 16_000,
            repository: repository)

        capture.emit(AudioChunk(
            pcm16kMonoFloat: Array(repeating: 0.5, count: 16_000),
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: 16_000))
        await fulfillment(of: [journalFailure], timeout: 5)
        await runtime.saveDictationAndPrepareForTermination()

        XCTAssertTrue(capture.didStop)
        XCTAssertFalse(infrastructure.durableJobCoordinator.hasActiveJobOrJournal)
        XCTAssertTrue(observations.diagnostics.contains { $0.contains("Audio journal checkpoint could not be persisted") })

        let recovered = try XCTUnwrap(runtime.jobMaintenanceStore.loadRecoverableDictations().first)
        XCTAssertEqual(recovered.id, activeIdentity.jobID)
        XCTAssertEqual(recovered.state, .failed)
        XCTAssertEqual(recovered.confirmedSampleCount, 16_000)
        XCTAssertTrue(recovered.hasConfirmedAudio)

        let wavURL = storageRoot.appendingPathComponent("confirmed-prefix.wav")
        try PCMJournalWAVConverter.convert(
            journalURL: infrastructure.audioJournalArtifactStore.audioJournalURL(jobID: recovered.id),
            sampleCount: recovered.confirmedSampleCount,
            destinationURL: wavURL,
            audioConfiguration: AudioProcessingConfiguration(),
            encoding: .pcm16)
        let wav = try Data(contentsOf: wavURL)
        XCTAssertEqual(wav.count, 44 + 16_000 * MemoryLayout<Int16>.size)
        var expectedConfirmedPCM = Data()
        for _ in 0..<16_000 {
            expectedConfirmedPCM.append(contentsOf: [0xFF, 0x1F])
        }
        XCTAssertEqual(Data(wav.dropFirst(44)), expectedConfirmedPCM)

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [retryRecording], timeout: 5)
        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        XCTAssertEqual(observations.recordingCount, 2)
    }

    func testJournalWriterCreationFailureReleasesOwnershipAndAllowsANewSession() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-writer-creation-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }
        let invalidJournalURL = storageRoot.appendingPathComponent("invalid-journal-directory", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidJournalURL, withIntermediateDirectories: true)

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: storageRoot)
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioProcessingQueue = AudioProcessingQueue(
            label: "cortexa.runtime-writer-creation-failure",
            qos: .userInitiated)
        let baseArtifacts = AudioJournalArtifactStore(
            directoryURL: AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: storageRoot))
        let failingArtifacts = FailOnceOnAudioJournalCreation(
            base: baseArtifacts,
            failingURL: invalidJournalURL)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: failingArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: storageRoot))
        let durableJobCoordinator = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: failingArtifacts,
            audioProcessingQueue: audioProcessingQueue)
        let infrastructure = DictationRuntimeInfrastructure(
            audioProcessingQueue: audioProcessingQueue,
            maintenanceStore: maintenanceStore,
            durableJobCoordinator: durableJobCoordinator,
            audioJournalArtifactStore: failingArtifacts)
        let capture = ImmediateAudioCapture()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: RuntimeLifecycleTestEngine(),
            copyTranscriptToClipboard: { _ in },
            infrastructure: infrastructure,
            sessionJobStore: durableJobCoordinator)
        let firstError = expectation(description: "Writer creation failure reaches runtime error status")
        let retryRecording = expectation(description: "A subsequent session starts after writer creation failure")
        var errorCount = 0
        runtime.onStatus = { status in
            if status == .error {
                errorCount += 1
                if errorCount == 1 { firstError.fulfill() }
            } else if status == .recording {
                retryRecording.fulfill()
            }
        }

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [firstError], timeout: 5)
        await runtime.saveDictationAndPrepareForTermination()

        XCTAssertFalse(durableJobCoordinator.hasActiveJobOrJournal)
        let failedJob = try XCTUnwrap(runtime.jobMaintenanceStore.loadRecoverableDictations().first)
        XCTAssertEqual(failedJob.state, .failed)
        XCTAssertEqual(failedJob.confirmedSampleCount, 0)
        XCTAssertFalse(failedJob.hasConfirmedAudio)
        XCTAssertEqual(failingArtifacts.failedCreationCount, 1)

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [retryRecording], timeout: 5)
        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        XCTAssertFalse(durableJobCoordinator.hasActiveJobOrJournal)
    }

    func testFinalizePipelinePersistsResultAndUsesInjectedClipboardDelivery() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-finalize-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        engine.resultText = "final transcript from runtime"
        let clipboard = LockedRuntimeClipboard()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { clipboard.copy($0) })
        let recordingExpectation = expectation(description: "Runtime reaches recording")
        let finalTranscriptExpectation = expectation(description: "Runtime finalizes and persists text")
        let finalEvent = LockedRuntimeFinalTranscript()
        runtime.onStatus = { status in
            if status == .recording {
                recordingExpectation.fulfill()
            }
        }
        runtime.onFinalTranscript = { event in
            finalEvent.store(event)
            finalTranscriptExpectation.fulfill()
        }

        let options = DictationStartOptions(
            mode: .finalize,
            language: .english,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "fermion.phonon2",
            selectedVoiceModelID: "fermion.phonon2",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .clipboardOnly,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))

        await runtime.start(options: options)
        await fulfillment(of: [recordingExpectation], timeout: 5)
        capture.emit(AudioChunk(
            pcm16kMonoFloat: Array(repeating: 0.25, count: 16_000),
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: 16_000))
        await runtime.stop()
        await fulfillment(of: [finalTranscriptExpectation], timeout: 5)

        XCTAssertEqual(clipboard.value, "final transcript from runtime")
        XCTAssertEqual(finalEvent.value?.text, "final transcript from runtime")
        XCTAssertEqual(finalEvent.value?.deliveryOutcome, .copiedToClipboard)
        XCTAssertNotNil(finalEvent.value?.jobID)
        XCTAssertTrue(capture.didStop)
        let persistedEntries = try runtime.jobMaintenanceStore.loadCompletedHistoryEntries()
        XCTAssertEqual(persistedEntries.count, 1)
        XCTAssertEqual(persistedEntries.first?.id, finalEvent.value?.jobID)
        XCTAssertEqual(persistedEntries.first?.text, "final transcript from runtime")
        XCTAssertEqual(persistedEntries.first?.deliveryStatus, .copiedToClipboard)
        XCTAssertNil(persistedEntries.first?.deliveryFailureDetail)
    }

    private func makeRuntime(
        storageRoot: URL,
        capture: any AudioCapture,
        engine: RuntimeLifecycleTestEngine,
        copyTranscriptToClipboard: @escaping @Sendable (String) -> Void
    ) -> DictationRuntime {
        let infrastructure = DictationRuntimeFactory.makeInfrastructure(
            storageRootDirectory: storageRoot)
        return makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: copyTranscriptToClipboard,
            infrastructure: infrastructure,
            sessionJobStore: infrastructure.durableJobCoordinator)
    }

    private func makeRuntime(
        storageRoot: URL,
        capture: any AudioCapture,
        engine: RuntimeLifecycleTestEngine,
        copyTranscriptToClipboard: @escaping @Sendable (String) -> Void,
        infrastructure: DictationRuntimeInfrastructure,
        sessionJobStore: any DictationSessionJobStoring
    ) -> DictationRuntime {
        let initialEngine = RuntimeLifecycleTestEngine()
        let modelURL = storageRoot.appendingPathComponent("phonon2.mlmodelc")
        let adapters = DictationRuntimeAdapters(
            audioCapture: capture,
            initialSpeechEngine: initialEngine,
            initialSpeechRuntime: .whisperCpp,
            makeSpeechEngine: { runtime in
                runtime == .fluidAudio ? engine : RuntimeLifecycleTestEngine()
            },
            speechModelArtifactLocator: SpeechModelArtifactLocator(
                whisperModelsDirectoryProvider: { storageRoot },
                parakeetModelURLProvider: { _ in modelURL },
                nativeModelURLProvider: { _ in modelURL }),
            requestAccessibilityPermission: { _ in true },
            copyTranscriptToClipboard: copyTranscriptToClipboard)
        return DictationRuntime(
            audioProcessingQueue: infrastructure.audioProcessingQueue,
            sessionJobStore: sessionJobStore,
            audioJournalStore: infrastructure.durableJobCoordinator,
            jobMaintenanceStore: infrastructure.maintenanceStore,
            reprocessingJobStore: infrastructure.durableJobCoordinator,
            audioJournalArtifactAccess: infrastructure.audioJournalArtifactStore,
            finalizationJobAccess: infrastructure.durableJobCoordinator,
            reprocessingOperation: nil,
            microphonePermissionOperation: { true },
            adapters: adapters)
    }

    private static func startOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "fermion.phonon2",
            selectedVoiceModelID: "fermion.phonon2",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }

    private func waitForCheckpoint(
        attemptID: UUID,
        sampleOffset: Int64,
        repository: SQLiteDictationJobRepository
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        var latestOffset: Int64 = 0
        while Date() < deadline {
            latestOffset = try repository.attempt(id: attemptID).checkpointOffset
            if latestOffset == sampleOffset { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw NSError(
            domain: "DictationRuntimeLifecycleIntegrationTests",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey:
                "Timed out waiting for checkpoint \(sampleOffset); latest confirmed offset was \(latestOffset)."])
    }

    private func installCheckpointFailureTrigger(databaseURL: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK, let database else {
            throw NSError(domain: "DictationRuntimeLifecycleIntegrationTests", code: 1)
        }
        defer { sqlite3_close(database) }
        let sql = """
            CREATE TRIGGER fail_unconfirmed_audio_checkpoint
            BEFORE UPDATE OF checkpoint_offset ON attempts
            WHEN NEW.checkpoint_offset > 16000
            BEGIN SELECT RAISE(ABORT, 'injected checkpoint metadata failure'); END;
            """
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(database))
            throw NSError(
                domain: "DictationRuntimeLifecycleIntegrationTests",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}

private final class FailOnceOnAudioJournalCreation: AudioJournalArtifactAccessing, @unchecked Sendable {
    private let base: AudioJournalArtifactStore
    private let failingURL: URL
    private let lock = NSLock()
    private var shouldFailCreation = true
    private var storedFailedCreationCount = 0

    init(base: AudioJournalArtifactStore, failingURL: URL) {
        self.base = base
        self.failingURL = failingURL
    }

    var failedCreationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedFailedCreationCount
    }

    func ensureDirectory() throws { try base.ensureDirectory() }

    func audioJournalURL(jobID: UUID) -> URL {
        lock.lock()
        defer { lock.unlock() }
        guard shouldFailCreation else { return base.audioJournalURL(jobID: jobID) }
        shouldFailCreation = false
        storedFailedCreationCount += 1
        return failingURL
    }

    func temporaryFinalizationWAVURL(jobID: UUID) -> URL {
        base.temporaryFinalizationWAVURL(jobID: jobID)
    }

    func containsJournal(jobID: UUID) throws -> Bool { try base.containsJournal(jobID: jobID) }

    func hasConfirmedAudio(jobID: UUID, sampleCount: Int64) throws -> Bool {
        try base.hasConfirmedAudio(jobID: jobID, sampleCount: sampleCount)
    }

    func acquireAudioJournalReadLease(jobID: UUID) throws -> AudioJournalReadLease {
        try base.acquireAudioJournalReadLease(jobID: jobID)
    }

    func acquireAudioJournalWriteLease(jobID: UUID) throws -> AudioJournalWriteLease {
        try base.acquireAudioJournalWriteLease(jobID: jobID)
    }

    func removeAudioJournal(jobID: UUID) throws { try base.removeAudioJournal(jobID: jobID) }

    func removeTemporaryFinalizationWAV(at url: URL) throws {
        try base.removeTemporaryFinalizationWAV(at: url)
    }

    func cleanupOrphanedAudioArtifacts(knownJobIDs: Set<UUID>) throws -> Int {
        try base.cleanupOrphanedAudioArtifacts(knownJobIDs: knownJobIDs)
    }
}

private final class BlockingStartAudioCapture: AudioCapture, @unchecked Sendable {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    private let startBegan = DispatchSemaphore(value: 0)
    private let resumeStart = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stopped = false

    var didStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func requestPermissions() async -> Bool { true }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try permit.begin(sessionID: sessionID)
        try start()
        if permit.isCancelled {
            try stop()
            throw CancellationError()
        }
    }

    func start() throws {
        startBegan.signal()
        resumeStart.wait()
    }

    func stop() throws {
        lock.lock()
        stopped = true
        lock.unlock()
        resumeStart.signal()
    }

    func waitUntilStartBegins() -> DispatchTimeoutResult {
        startBegan.wait(timeout: .now() + 5)
    }
}

private final class BlockingBeginDictationSessionJobStore: DictationSessionJobStoring, @unchecked Sendable {
    private let base: any DictationSessionJobStoring
    private let beginStarted = DispatchSemaphore(value: 0)
    private let allowBegin = DispatchSemaphore(value: 0)

    init(base: any DictationSessionJobStoring) {
        self.base = base
    }

    var activeJobIdentity: ActiveDictationJobIdentity? {
        base.activeJobIdentity
    }

    func waitUntilBeginStarts() -> DispatchTimeoutResult {
        beginStarted.wait(timeout: .now() + 5)
    }

    func allowBeginToFinish() {
        allowBegin.signal()
    }

    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping DictationAudioJournalFailureHandler
    ) throws -> UUID {
        beginStarted.signal()
        guard allowBegin.wait(timeout: .now() + 5) == .success else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        return try base.begin(
            configuration: configuration,
            runtimeMode: runtimeMode,
            sessionID: sessionID,
            onFailure: onFailure)
    }

    func transition(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String?,
        failureMessage: String?
    ) throws {
        try base.transition(
            sessionID: sessionID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage)
    }

    func persistASRCheckpoint(
        sessionID: UUID,
        transcript: String,
        recognizedLanguageCode: String?
    ) throws {
        try base.persistASRCheckpoint(
            sessionID: sessionID,
            transcript: transcript,
            recognizedLanguageCode: recognizedLanguageCode)
    }

    func persistFinalResult(
        _ transcript: String,
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws -> DictationResultRevision? {
        try base.persistFinalResult(
            transcript,
            sessionID: sessionID,
            onAudioRemovalFailure: onAudioRemovalFailure)
    }

    func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?
    ) throws {
        try base.finalizeDeliveryStatus(
            revisionID: revisionID,
            status: status,
            failureDetail: failureDetail)
    }

    func discardActiveJob(
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws {
        try base.discardActiveJob(
            sessionID: sessionID,
            onAudioRemovalFailure: onAudioRemovalFailure)
    }
}

private final class CapturingAudioJournalFailureSessionJobStore: DictationSessionJobStoring, @unchecked Sendable {
    private struct CapturedFailure {
        let jobID: UUID
        let handler: DictationAudioJournalFailureHandler
    }

    private let base: any DictationSessionJobStoring
    private let lock = NSLock()
    private var failuresBySessionID: [UUID: CapturedFailure] = [:]

    init(base: any DictationSessionJobStoring) {
        self.base = base
    }

    var activeJobIdentity: ActiveDictationJobIdentity? {
        base.activeJobIdentity
    }

    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping DictationAudioJournalFailureHandler
    ) throws -> UUID {
        let jobID = try base.begin(
            configuration: configuration,
            runtimeMode: runtimeMode,
            sessionID: sessionID,
            onFailure: onFailure)
        lock.lock()
        failuresBySessionID[sessionID] = CapturedFailure(jobID: jobID, handler: onFailure)
        lock.unlock()
        return jobID
    }

    func emitFailure(forSessionID sessionID: UUID, error: Error) throws {
        lock.lock()
        let failure = failuresBySessionID[sessionID]
        lock.unlock()
        guard let failure else {
            throw NSError(domain: "CapturedAudioJournalFailureSessionJobStore", code: 1)
        }
        failure.handler(error, failure.jobID, sessionID)
    }

    func transition(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String?,
        failureMessage: String?
    ) throws {
        try base.transition(
            sessionID: sessionID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage)
    }

    func persistASRCheckpoint(
        sessionID: UUID,
        transcript: String,
        recognizedLanguageCode: String?
    ) throws {
        try base.persistASRCheckpoint(
            sessionID: sessionID,
            transcript: transcript,
            recognizedLanguageCode: recognizedLanguageCode)
    }

    func persistFinalResult(
        _ transcript: String,
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws -> DictationResultRevision? {
        try base.persistFinalResult(
            transcript,
            sessionID: sessionID,
            onAudioRemovalFailure: onAudioRemovalFailure)
    }

    func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?
    ) throws {
        try base.finalizeDeliveryStatus(
            revisionID: revisionID,
            status: status,
            failureDetail: failureDetail)
    }

    func discardActiveJob(
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws {
        try base.discardActiveJob(
            sessionID: sessionID,
            onAudioRemovalFailure: onAudioRemovalFailure)
    }
}

private final class ImmediateAudioCapture: AudioCapture, @unchecked Sendable {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    private let lock = NSLock()
    private var storedDidStop = false

    func emit(_ chunk: AudioChunk) {
        onChunk?(chunk)
    }

    var didStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedDidStop
    }

    func requestPermissions() async -> Bool { true }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try permit.begin(sessionID: sessionID)
        try start()
        if permit.isCancelled {
            try stop()
            throw CancellationError()
        }
    }
    func start() throws {}
    func stop() throws {
        lock.lock()
        storedDidStop = true
        lock.unlock()
    }
}

private final class RuntimeLifecycleTestEngine: SpeechRecognitionEngine, @unchecked Sendable {
    var onFailure: ((Error) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onPartial: ((PartialTranscript) -> Void)?
    var onFinalSegment: ((FinalSegment) -> Void)?
    var resultText = ""

    private let lock = NSLock()
    private var storedDidCancelStreaming = false

    var didCancelStreaming: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedDidCancelStreaming
    }

    func prepare(modelAt path: URL, config: ASRConfig) async throws {}
    func startStreaming() throws {}
    func startStreamingForFileTranscription() throws {}
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {}
    func finishStreamingForFileTranscription() async throws {}
    func stopStreaming() async throws -> FinalTranscript {
        FinalTranscript(text: resultText, segments: [], language: nil)
    }
    func resetStreaming() {}
    func cancelStreaming() {
        lock.lock()
        storedDidCancelStreaming = true
        lock.unlock()
    }
    func cancelStreamingAndWait() async { cancelStreaming() }
    func releaseResources() {}
    func transcribeFile(url: URL) async throws -> FinalTranscript {
        FinalTranscript(text: resultText, segments: [], language: nil)
    }
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }

    func emitFailure() {
        onFailure?(NSError(domain: "RuntimeLifecycleTestEngine", code: 1))
    }
}

private final class LockedCheckpointFailureObservations: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var messages: [String] = []

    func incrementRecordingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    func appendDiagnostic(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        messages.append(message)
    }

    var recordingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var diagnostics: [String] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }
}

private final class LockedRuntimeClipboard: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = ""

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func copy(_ text: String) {
        lock.lock()
        storedValue = text
        lock.unlock()
    }
}

private final class LockedRuntimeFinalTranscript: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: FinalTranscriptEvent?

    var value: FinalTranscriptEvent? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func store(_ event: FinalTranscriptEvent) {
        lock.lock()
        storedValue = event
        lock.unlock()
    }
}

private final class LockedRuntimeStatuses: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [DictationRuntimeStatus] = []

    var values: [DictationRuntimeStatus] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    func append(_ value: DictationRuntimeStatus) {
        lock.lock()
        storedValues.append(value)
        lock.unlock()
    }
}

private final class LockedRuntimeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Bool) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}
