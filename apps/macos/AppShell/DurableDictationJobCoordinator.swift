import AudioCore
import Foundation
import JobPersistence
import SnippetCore

struct ActiveDurableDictationJob {
    let repository: any DictationJobRepository
    let jobID: UUID
    let attemptID: UUID
    let sessionID: UUID
}

final class AudioJournalReadLease: @unchecked Sendable {
    private let releaseOperation: () -> Void
    private let lock = NSLock()
    private var isReleased = false

    init(releaseOperation: @escaping () -> Void) {
        self.releaseOperation = releaseOperation
    }

    func release() {
        let shouldRelease = withLock {
            guard !isReleased else { return false }
            isReleased = true
            return true
        }
        if shouldRelease { releaseOperation() }
    }

    deinit {
        release()
    }

    private func withLock<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}

final class DurableDictationJobCoordinator: @unchecked Sendable {
    typealias AudioJournalFailureHandler = DictationAudioJournalFailureHandler

    private struct ActiveJob {
        let jobID: UUID
        let attemptID: UUID
        let sessionID: UUID
    }

    private let lock = NSLock()
    private let repositoryProvider: any DictationJobRepositoryProviding
    private let historyFileURL: URL
    let audioJournalArtifactStore: any AudioJournalArtifactAccessing
    var audioJournalDirectoryURL: URL { audioJournalArtifactStore.audioJournalDirectoryURL }

    private var activeJobValue: ActiveJob?
    private var activeRepository: (any DictationJobRepository)?
    private var audioRetentionPolicy: AudioRetentionPolicy = .immediately
    private let audioJournalRecordingStore: PCMJournalRecordingStore

    init(
        repositoryProvider: any DictationJobRepositoryProviding,
        audioJournalArtifactStore: any AudioJournalArtifactAccessing,
        historyFileURL: URL,
        processQueue: DispatchQueue
    ) {
        self.repositoryProvider = repositoryProvider
        self.audioJournalArtifactStore = audioJournalArtifactStore
        self.historyFileURL = historyFileURL
        self.audioJournalRecordingStore = PCMJournalRecordingStore(processQueue: processQueue)
    }

    private func withLock<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    private func openRepository() throws -> any DictationJobRepository {
        try repositoryProvider.openRepository()
    }

    var activeJob: ActiveDurableDictationJob? {
        withLock {
            guard let activeJobValue, let activeRepository else { return nil }
            return ActiveDurableDictationJob(
                repository: activeRepository,
                jobID: activeJobValue.jobID,
                attemptID: activeJobValue.attemptID,
                sessionID: activeJobValue.sessionID)
        }
    }

    var activeJobIdentity: ActiveDictationJobIdentity? {
        withLock {
            guard let activeJobValue else { return nil }
            return ActiveDictationJobIdentity(
                jobID: activeJobValue.jobID,
                attemptID: activeJobValue.attemptID,
                sessionID: activeJobValue.sessionID)
        }
    }

    func loadAttempt(id: UUID) throws -> DictationProcessingAttempt {
        try openRepository().attempt(id: id)
    }

    func loadReprocessingSnapshot(
        jobID: UUID
    ) throws -> (job: DictationJob, sourceAttempt: DictationProcessingAttempt, activeResult: DictationResultRevision?) {
        let repository = try openRepository()
        let job = try repository.job(id: jobID)
        guard job.state != .deleting else {
            throw JobPersistenceError.invalidData(
                "Dieses Diktat wird gelöscht und kann nicht mehr verarbeitet werden.")
        }
        let attempts = try repository.listAttempts(jobID: jobID)
        guard let sourceAttempt = attempts.max(by: { $0.updatedAt < $1.updatedAt }) else {
            throw JobPersistenceError.invalidData("Für dieses Diktat gibt es keinen Verarbeitungssnapshot.")
        }
        let activeResult = try repository.resultRevisions(jobID: jobID).first(where: \.isActive)
        return (job, sourceAttempt, activeResult)
    }

    func beginReprocessingAttempt(_ attempt: DictationProcessingAttempt, updatedAt: Date) throws {
        try openRepository().beginAttempt(attempt, updatedAt: updatedAt)
    }

    func saveReprocessingASRCheckpoint(
        attemptID: UUID,
        transcript: String,
        recognizedLanguageCode: String?,
        updatedAt: Date
    ) throws {
        try openRepository().saveASRCheckpoint(
            attemptID: attemptID,
            transcript: transcript,
            recognizedLanguageCode: recognizedLanguageCode,
            updatedAt: updatedAt)
    }

    func appendReprocessingResult(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date
    ) throws -> UUID {
        try openRepository().appendResultRevision(
            jobID: jobID,
            attemptID: attemptID,
            transcript: transcript,
            createdAt: createdAt).id
    }

    func recordReprocessingFailure(
        job: DictationJob,
        attemptID: UUID,
        wasCancelled: Bool,
        failureMessage: String?,
        updatedAt: Date
    ) throws {
        let jobState: DictationJobState = job.activeResultRevisionID == nil
            ? (wasCancelled ? .interrupted : .failed) : job.state
        try openRepository().transitionJobAndAttempt(
            jobID: job.id,
            attemptID: attemptID,
            jobState: jobState,
            attemptState: wasCancelled ? .interrupted : .failed,
            checkpointStage: nil,
            failureMessage: wasCancelled ? nil : failureMessage,
            updatedAt: updatedAt)
    }

    var hasActiveJobOrJournal: Bool {
        withLock { activeJobValue != nil } || audioJournalRecordingStore.hasOpenJournal
    }

    var isAudioJournalOpen: Bool {
        audioJournalRecordingStore.hasOpenJournal
    }

    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping AudioJournalFailureHandler
    ) throws -> UUID {
        let repository = try openRepository()
        try audioJournalArtifactStore.ensureDirectory()

        let now = Date()
        let jobID = UUID()
        let attemptID = UUID()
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
            checkpointStage: DictationProcessingCheckpointStage.capture.rawValue,
            checkpointOffset: 0,
            failureMessage: nil)

        try repository.createJobAndAttempt(job: job, attempt: attempt)
        withLock {
            activeRepository = repository
            activeJobValue = ActiveJob(jobID: jobID, attemptID: attemptID, sessionID: sessionID)
        }

        try audioJournalRecordingStore.start(
            jobID: jobID,
            attemptID: attemptID,
            sessionID: sessionID,
            journalURL: audioJournalURL(jobID: jobID),
            checkpointHandler: { sampleOffset in
                try repository.updateAudioCheckpoint(
                    attemptID: attemptID, sampleOffset: sampleOffset, updatedAt: Date())
            },
            failureHandler: onFailure)
        return jobID
    }

    func transition(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String?,
        failureMessage: String?
    ) throws {
        guard let job = activeJob, job.sessionID == sessionID else { throw CancellationError() }
        try job.repository.transitionJobAndAttempt(
            jobID: job.jobID,
            attemptID: job.attemptID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage,
            updatedAt: Date())
    }

    func persistASRCheckpoint(
        sessionID: UUID,
        transcript: String,
        recognizedLanguageCode: String?
    ) throws {
        guard let job = activeJob, job.sessionID == sessionID else { throw CancellationError() }
        try job.repository.saveASRCheckpoint(
            attemptID: job.attemptID,
            transcript: transcript,
            recognizedLanguageCode: recognizedLanguageCode,
            updatedAt: Date())
    }

    func persistFinalResult(
        _ transcript: String,
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws -> UUID? {
        guard let job = activeJob, job.sessionID == sessionID else { throw CancellationError() }
        _ = try job.repository.appendResultRevision(
            jobID: job.jobID,
            attemptID: job.attemptID,
            transcript: transcript,
            createdAt: Date())
        applyAudioRetentionIfNeeded(jobID: job.jobID, onFailure: onAudioRemovalFailure)
        withLock {
            if activeJobValue?.jobID == job.jobID,
               activeJobValue?.sessionID == sessionID {
                activeJobValue = nil
                activeRepository = nil
            }
        }
        return job.jobID
    }

    func deleteHistoryJob(id: UUID, activeReprocessJobID: UUID?) throws {
        let repository = try openRepository()
        guard !withLock({ activeJobValue?.jobID == id || activeReprocessJobID == id }) else {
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
        let repository = try openRepository()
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
        guard failures.isEmpty else { throw DictationRuntimeError.pendingDeletionCleanupFailed(failures) }
        return completedIDs
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        let repository = try openRepository()
        let jobIDs = Set(try repository.listJobs(limit: Int.max).map(\.id))
        return try audioJournalArtifactStore.cleanupOrphanedAudioArtifacts(knownJobIDs: jobIDs)
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try openRepository().interruptOrphanedJobs(updatedAt: Date())
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        let repository = try openRepository()
        let activeHistoryJobIDs = try repository.activeHistoryJobIDs()
        return try repository.listRecoveryJobs().compactMap { job in
            let hasAudioJournal = audioJournalArtifactStore.containsJournal(jobID: job.id)
            let hasActiveResult = activeHistoryJobIDs.contains(job.id)
            guard job.state != .completed || hasAudioJournal || hasActiveResult else { return nil }
            let attempts = try repository.listAttempts(jobID: job.id)
            guard let attempt = attempts.max(by: { $0.updatedAt < $1.updatedAt }) else { return nil }
            let hasActiveTranscript = attempt.configuration.pipelineVersion > 0 && hasActiveResult
            let canResumeTextProcessing = attempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
                && attempt.asrTranscript?.isEmpty == false
            let audioAvailable = hasAudioJournal
                && audioJournalArtifactStore.hasConfirmedAudio(
                    jobID: job.id,
                    sampleCount: attempt.checkpointOffset)
            guard job.state != .completed || audioAvailable || hasActiveTranscript || canResumeTextProcessing else { return nil }
            return RecoverableDictationSummary(
                id: job.id,
                createdAt: job.createdAt,
                state: job.state,
                modelID: attempt.configuration.modelID,
                languageCode: attempt.configuration.languageCode,
                confirmedSampleCount: attempt.checkpointOffset,
                hasConfirmedAudio: audioAvailable,
                canResumeTextProcessing: canResumeTextProcessing,
                canReprocessText: hasActiveTranscript,
                failureMessage: attempt.failureMessage)
        }
    }

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] {
        try openRepository().listActiveHistoryResults().map { result in
            TranscriptHistoryEntry(
                id: result.jobID,
                createdAt: result.createdAt,
                text: result.transcript,
                languageCode: result.languageCode,
                mode: result.pipeline == .live ? "streaming" : "finalize")
        }
    }

    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int {
        let records = entries.map {
            LegacyTranscriptRecord(
                id: $0.id,
                createdAt: $0.createdAt,
                transcript: $0.text,
                languageCode: $0.languageCode,
                mode: $0.mode)
        }
        return try openRepository().importLegacyHistory(records)
    }

    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        withLock { audioRetentionPolicy = policy }
    }

    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws {
        let repository = try openRepository()
        let completedJobs = try repository.listJobs(limit: Int.max).filter { $0.state == .completed }
        var failures: [String] = []
        for job in completedJobs {
            guard let activeRevision = try repository.resultRevisions(jobID: job.id).first(where: \.isActive) else {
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
        guard failures.isEmpty else { throw DictationRuntimeError.audioRetentionCleanupFailed(failures) }
    }

    func discardActiveJob(
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws {
        guard let job = activeJob, job.sessionID == sessionID else { throw CancellationError() }
        try job.repository.deleteJob(id: job.jobID)
        do {
            try removeAudioJournalThrowing(jobID: job.jobID)
        } catch {
            onAudioRemovalFailure(error)
        }
        withLock {
            if activeJobValue?.jobID == job.jobID,
               activeJobValue?.sessionID == sessionID {
                activeJobValue = nil
                activeRepository = nil
            }
        }
    }

    func audioJournalURL(jobID: UUID) -> URL {
        audioJournalArtifactStore.audioJournalURL(jobID: jobID)
    }

    func acquireAudioJournalReadLease(jobID: UUID) -> AudioJournalReadLease {
        audioJournalArtifactStore.acquireAudioJournalReadLease(jobID: jobID)
    }

    func appendAudio(sessionID: UUID, samples: [Float]) throws {
        try audioJournalRecordingStore.append(sessionID: sessionID, samples: samples)
    }

    func flushAudioJournalBuffer() throws {
        try audioJournalRecordingStore.flush()
    }

    func clearAudioJournalBuffer() {
        audioJournalRecordingStore.clearBufferedSamples()
    }

    func finishAudioJournal() async throws {
        try await audioJournalRecordingStore.finish()
    }

    func finishAndClearSession(sessionID: UUID, onError: @escaping (Error) -> Void) {
        audioJournalRecordingStore.finishAndClearSession(
            sessionID: sessionID,
            onError: onError,
            onSessionCleared: { [weak self] in
                self?.withLock {
                    guard self?.activeJobValue?.sessionID == sessionID else { return }
                    self?.activeJobValue = nil
                    self?.activeRepository = nil
                }
            })
    }

    func waitForJournalFinish() async {
        await audioJournalRecordingStore.waitForFinish()
    }

    private func applyAudioRetentionIfNeeded(jobID: UUID, onFailure: (Error) -> Void) {
        let policy = withLock { audioRetentionPolicy }
        guard !policy.retainsAudio(completedAt: Date(), now: Date()) else { return }
        do {
            try removeAudioJournalThrowing(jobID: jobID)
        } catch {
            onFailure(error)
        }
    }

    func removeAudioJournal(jobID: UUID) throws {
        try audioJournalArtifactStore.removeAudioJournal(jobID: jobID)
    }

    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        applyAudioRetentionIfNeeded(jobID: jobID, onFailure: onFailure)
    }

    private func removeAudioJournalThrowing(jobID: UUID) throws {
        try audioJournalArtifactStore.removeAudioJournal(jobID: jobID)
    }
}
