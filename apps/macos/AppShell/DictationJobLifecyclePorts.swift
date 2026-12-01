import Foundation
import JobPersistence

typealias DictationAudioJournalFailureHandler = (Error, UUID, UUID) -> Void

/// Runtime-facing job operations. This boundary keeps SQLite and filesystem
/// coordination details out of the dictation orchestration code.
protocol DictationSessionJobStoring: Sendable {
    var activeJob: ActiveDurableDictationJob? { get }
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
    ) throws -> UUID?
    func discardActiveJob(sessionID: UUID, onAudioRemovalFailure: (Error) -> Void) throws
}

protocol DictationAudioJournalControlling: Sendable {
    var hasActiveJobOrJournal: Bool { get }
    var isAudioJournalOpen: Bool { get }
    var audioJournalDirectoryURL: URL { get }
    func audioJournalURL(jobID: UUID) -> URL
    func appendAudio(sessionID: UUID, samples: [Float]) throws
    func flushAudioJournalBuffer() throws
    func clearAudioJournalBuffer()
    func finishAudioJournal() async throws
    func finishAndClearSession(sessionID: UUID, onError: @escaping (Error) -> Void)
    func waitForJournalFinish() async
}

protocol DictationJobMaintenanceStoring: Sendable {
    func deleteHistoryJob(id: UUID, activeReprocessJobID: UUID?) throws
    func cleanupPendingJobDeletions() throws -> [UUID]
    func cleanupOrphanedAudioArtifacts() throws -> Int
    func markOrphanedJobsInterrupted() throws -> [UUID]
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary]
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry]
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy)
    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws
}

protocol DictationReprocessingJobAccessing: Sendable {
    func openRepository() throws -> any DictationJobRepository
    var audioJournalDirectoryURL: URL { get }
    func audioJournalURL(jobID: UUID) -> URL
    func acquireAudioJournalReadLease(jobID: UUID) -> AudioJournalReadLease
    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void)
}

protocol DictationFinalizationJobAccessing: DictationSessionJobStoring, DictationAudioJournalControlling {}

extension DurableDictationJobCoordinator: DictationSessionJobStoring, DictationAudioJournalControlling,
    DictationJobMaintenanceStoring, DictationReprocessingJobAccessing, DictationFinalizationJobAccessing {}
