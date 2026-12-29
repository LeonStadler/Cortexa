import AudioCore
import Foundation
import JobPersistence
import SnippetCore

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

final class AudioJournalWriteLease: @unchecked Sendable {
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

struct DurableDictationJobStartRecoveryError: Error, Equatable, LocalizedError, Sendable {
    let journalStartFailure: String
    let recoveryFailures: [String]

    var errorDescription: String? {
        "Audiojournal konnte nicht geöffnet werden: \(journalStartFailure). "
            + recoveryFailures.joined(separator: "; ")
    }
}

final class DurableDictationJobCoordinator: @unchecked Sendable {
    typealias AudioJournalFailureHandler = DictationAudioJournalFailureHandler

    private struct ActiveJob {
        let repository: any DictationJobRepository
        let jobID: UUID
        let attemptID: UUID
        let sessionID: UUID
    }

    private let lock = NSLock()
    private let repositoryProvider: any DictationJobRepositoryProviding
    private let maintenanceStore: any DictationJobMaintenanceStoring
    let audioJournalArtifactStore: any AudioJournalArtifactAccessing
    private var activeJobValue: ActiveJob?
    private var startInProgress = false
    private let audioJournalRecordingStore: PCMJournalRecordingStore

    init(
        repositoryProvider: any DictationJobRepositoryProviding,
        maintenanceStore: any DictationJobMaintenanceStoring,
        audioJournalArtifactStore: any AudioJournalArtifactAccessing,
        audioProcessingQueue: AudioProcessingQueue
    ) {
        self.repositoryProvider = repositoryProvider
        self.maintenanceStore = maintenanceStore
        self.audioJournalArtifactStore = audioJournalArtifactStore
        self.audioJournalRecordingStore = PCMJournalRecordingStore(
            audioProcessingQueue: audioProcessingQueue)
    }

    private func withLock<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    private func openRepository() throws -> any DictationJobRepository {
        try repositoryProvider.openRepository()
    }

    private var activeJob: ActiveJob? {
        withLock { activeJobValue }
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
    ) throws -> (job: DictationJob, sourceAttempt: DictationProcessingAttempt, activeResult: DictationResultRevision?, activeAttempt: DictationProcessingAttempt?, boundResult: DictationResultRevision?) {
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
        let revisions = try repository.resultRevisions(jobID: jobID)
        let activeResult = revisions.first(where: \.isActive)
        let activeAttempt = activeResult.flatMap { result in attempts.first { $0.id == result.attemptID } }
        let boundResult = revisions.first { $0.id == sourceAttempt.sourceResultRevisionID }
        return (job, sourceAttempt, activeResult, activeAttempt, boundResult)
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
        withLock { activeJobValue != nil || startInProgress } || audioJournalRecordingStore.hasOpenJournal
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
        let accepted = withLock { () -> Bool in
            guard activeJobValue == nil, !startInProgress else { return false }
            startInProgress = true
            return true
        }
        guard accepted else {
            throw JobPersistenceError.invalidData("Ein Diktatjob wird bereits gestartet oder verarbeitet.")
        }
        defer { withLock { startInProgress = false } }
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

        let writerLease = try audioJournalArtifactStore.acquireAudioJournalWriteLease(jobID: jobID)
        do {
            try repository.createJobAndAttempt(job: job, attempt: attempt)
        } catch {
            writerLease.release()
            throw error
        }
        withLock {
            activeJobValue = ActiveJob(
                repository: repository,
                jobID: jobID,
                attemptID: attemptID,
                sessionID: sessionID)
        }

        do {
            try audioJournalRecordingStore.start(
                jobID: jobID,
                attemptID: attemptID,
                sessionID: sessionID,
                journalURL: audioJournalURL(jobID: jobID),
                checkpointHandler: { sampleOffset in
                    try repository.updateAudioCheckpoint(
                        attemptID: attemptID, sampleOffset: sampleOffset, updatedAt: Date())
                },
                failureHandler: onFailure,
                writerLease: writerLease)
        } catch let journalStartError {
            writerLease.release()
            withLock {
                guard activeJobValue?.jobID == jobID,
                      activeJobValue?.sessionID == sessionID else { return }
                activeJobValue = nil
            }

            var recoveryFailures: [String] = []
            do {
                try repository.transitionJobAndAttempt(
                    jobID: jobID,
                    attemptID: attemptID,
                    jobState: .failed,
                    attemptState: .failed,
                    checkpointStage: nil,
                    failureMessage: journalStartError.localizedDescription,
                    updatedAt: Date())
            } catch {
                recoveryFailures.append("Jobstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
            }
            do {
                try audioJournalArtifactStore.removeAudioJournal(jobID: jobID)
            } catch {
                recoveryFailures.append("Unvollständiges Audiojournal konnte nicht entfernt werden: \(error.localizedDescription)")
            }

            guard recoveryFailures.isEmpty else {
                throw DurableDictationJobStartRecoveryError(
                    journalStartFailure: journalStartError.localizedDescription,
                    recoveryFailures: recoveryFailures)
            }
            throw journalStartError
        }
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
    ) throws -> DictationResultRevision? {
        guard let job = activeJob, job.sessionID == sessionID else { throw CancellationError() }
        let revision = try job.repository.appendPendingDeliveryResultRevision(
            jobID: job.jobID,
            attemptID: job.attemptID,
            transcript: transcript,
            createdAt: Date())
        maintenanceStore.applyAudioRetention(jobID: job.jobID, onFailure: onAudioRemovalFailure)
        withLock {
            if activeJobValue?.jobID == job.jobID,
               activeJobValue?.sessionID == sessionID {
                activeJobValue = nil
            }
        }
        return revision
    }

    func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?
    ) throws {
        try openRepository().finalizeDeliveryStatus(
            revisionID: revisionID,
            status: status,
            failureDetail: failureDetail,
            updatedAt: Date())
    }

    func discardActiveJob(
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws {
        guard let job = activeJob, job.sessionID == sessionID else { throw CancellationError() }
        try job.repository.beginJobDeletion(id: job.jobID, updatedAt: Date())
        withLock {
            if activeJobValue?.jobID == job.jobID,
               activeJobValue?.sessionID == sessionID {
                activeJobValue = nil
            }
        }
        do {
            try audioJournalArtifactStore.removeAudioJournal(jobID: job.jobID)
        } catch {
            onAudioRemovalFailure(error)
            return
        }
        try job.repository.deleteJob(id: job.jobID)
    }

    private func audioJournalURL(jobID: UUID) -> URL {
        audioJournalArtifactStore.audioJournalURL(jobID: jobID)
    }

    func acquireAudioJournalReadLease(jobID: UUID) throws -> AudioJournalReadLease {
        try audioJournalArtifactStore.acquireAudioJournalReadLease(jobID: jobID)
    }

    func appendAudio(sessionID: UUID, samples: [Float]) throws {
        try audioJournalRecordingStore.append(sessionID: sessionID, samples: samples)
    }

    func appendAudio(sessionID: UUID, samples: [Float], sampleBudget: PCMJournalSampleBudget) throws {
        try audioJournalRecordingStore.append(sessionID: sessionID, samples: samples, sampleBudget: sampleBudget)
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

    func finishAndClearSession(sessionID: UUID, onError: @escaping @Sendable (Error) -> Void) {
        audioJournalRecordingStore.finishAndClearSession(
            sessionID: sessionID,
            onError: onError,
            onSessionCleared: { [weak self] in
                self?.withLock {
                    guard self?.activeJobValue?.sessionID == sessionID else { return }
                    self?.activeJobValue = nil
                }
            })
    }

    func waitForJournalFinish() async {
        await audioJournalRecordingStore.waitForFinish()
    }

    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        maintenanceStore.applyAudioRetention(jobID: jobID, onFailure: onFailure)
    }
}
