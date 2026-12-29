import AudioCore
import Foundation
import JobPersistence

typealias DictationAudioJournalFailureHandler = @Sendable (Error, UUID, UUID) -> Void

protocol DictationJobRepositoryProviding: Sendable {
    func openRepository() throws -> any DictationJobRepository
}

struct ActiveDictationJobIdentity: Sendable {
    let jobID: UUID
    let attemptID: UUID
    let sessionID: UUID
}

/// Runtime-facing job operations. This boundary keeps SQLite and filesystem
/// coordination details out of the dictation orchestration code.
protocol DictationSessionJobStoring: Sendable {
    var activeJobIdentity: ActiveDictationJobIdentity? { get }
    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping DictationAudioJournalFailureHandler
    ) throws -> UUID
    func transition(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String?,
        failureMessage: String?
    ) throws
    func persistASRCheckpoint(sessionID: UUID, transcript: String, recognizedLanguageCode: String?) throws
    func persistFinalResult(
        _ transcript: String,
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws -> DictationResultRevision?
    func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?
    ) throws
    func discardActiveJob(sessionID: UUID, onAudioRemovalFailure: (Error) -> Void) throws
}

protocol DictationAudioJournalControlling: Sendable {
    var hasActiveJobOrJournal: Bool { get }
    var isAudioJournalOpen: Bool { get }
    func appendAudio(sessionID: UUID, samples: [Float]) throws
    func appendAudio(sessionID: UUID, samples: [Float], sampleBudget: PCMJournalSampleBudget) throws
    func flushAudioJournalBuffer() throws
    func clearAudioJournalBuffer()
    func finishAudioJournal() async throws
    func finishAndClearSession(sessionID: UUID, onError: @escaping @Sendable (Error) -> Void)
    func waitForJournalFinish() async
}

protocol AudioRetentionApplying: Sendable {
    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void)
}

protocol DictationJobMaintenanceStoring: AudioRetentionApplying {
    func deleteHistoryJob(id: UUID) throws
    func cleanupPendingJobDeletions() throws -> [UUID]
    func cleanupOrphanedAudioArtifacts() throws -> Int
    func markOrphanedJobsInterrupted() throws -> [UUID]
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary]
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry]
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy)
    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws
}

protocol AudioJournalArtifactAccessing: Sendable {
    func ensureDirectory() throws
    func audioJournalURL(jobID: UUID) -> URL
    func temporaryFinalizationWAVURL(jobID: UUID) -> URL
    func containsJournal(jobID: UUID) throws -> Bool
    func hasConfirmedAudio(jobID: UUID, sampleCount: Int64) throws -> Bool
    func acquireAudioJournalReadLease(jobID: UUID) throws -> AudioJournalReadLease
    func acquireAudioJournalWriteLease(jobID: UUID) throws -> AudioJournalWriteLease
    func removeAudioJournal(jobID: UUID) throws
    func removeAudioJournals(jobIDs: [UUID], shouldRemove: (UUID) -> Bool) -> [UUID: Error]
    func removeTemporaryFinalizationWAV(at url: URL) throws
    func cleanupOrphanedAudioArtifacts(knownJobIDs: Set<UUID>) throws -> Int
}

extension AudioJournalArtifactAccessing {
    func removeAudioJournals(jobIDs: [UUID], shouldRemove: (UUID) -> Bool) -> [UUID: Error] {
        var failures: [UUID: Error] = [:]
        for id in jobIDs where shouldRemove(id) {
            do { try removeAudioJournal(jobID: id) } catch { failures[id] = error }
        }
        return failures
    }
}

protocol DictationReprocessingJobStoring: AudioRetentionApplying {
    func loadReprocessingSnapshot(
        jobID: UUID
    ) throws -> (job: DictationJob, sourceAttempt: DictationProcessingAttempt, activeResult: DictationResultRevision?, activeAttempt: DictationProcessingAttempt?, boundResult: DictationResultRevision?)
    func beginReprocessingAttempt(_ attempt: DictationProcessingAttempt, updatedAt: Date) throws
    func saveReprocessingASRCheckpoint(
        attemptID: UUID,
        transcript: String,
        recognizedLanguageCode: String?,
        updatedAt: Date
    ) throws
    func appendReprocessingResult(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date
    ) throws -> UUID
    func recordReprocessingFailure(
        job: DictationJob,
        attemptID: UUID,
        wasCancelled: Bool,
        failureMessage: String?,
        updatedAt: Date
    ) throws
}

protocol DictationFinalizationJobAccessing: DictationSessionJobStoring, DictationAudioJournalControlling {
    func loadAttempt(id: UUID) throws -> DictationProcessingAttempt
}

extension DurableDictationJobCoordinator: DictationSessionJobStoring, DictationAudioJournalControlling,
    DictationReprocessingJobStoring, DictationFinalizationJobAccessing {}

extension AudioJournalArtifactStore: AudioJournalArtifactAccessing {}
