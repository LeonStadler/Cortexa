import Foundation
import JobPersistence
import SnippetCore

/// Owns startup recovery, history projection, retention, and deletion maintenance.
final class SQLiteDictationJobMaintenanceStore: DictationJobMaintenanceStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let repositoryProvider: any DictationJobRepositoryProviding
    private let audioArtifacts: any AudioJournalArtifactAccessing
    private let historyFileURL: URL
    private var audioRetentionPolicy: AudioRetentionPolicy?

    init(
        repositoryProvider: any DictationJobRepositoryProviding,
        audioArtifacts: any AudioJournalArtifactAccessing,
        historyFileURL: URL
    ) {
        self.repositoryProvider = repositoryProvider
        self.audioArtifacts = audioArtifacts
        self.historyFileURL = historyFileURL
    }

    func deleteHistoryJob(id: UUID) throws {
        let repository = try repositoryProvider.openRepository()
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

        try audioArtifacts.removeAudioJournal(jobID: id)
        guard hasDurableJob else { return }
        do {
            try repository.deleteJob(id: id)
        } catch JobPersistenceError.notFound {
            // A concurrent recovery sweep may have completed this idempotent deletion.
        }
    }

    func cleanupPendingJobDeletions() throws -> [UUID] {
        let repository = try repositoryProvider.openRepository()
        let pendingJobs = try repository.listJobs(limit: Int.max).filter { $0.state == .deleting }
        var completedIDs: [UUID] = []
        var failures: [String] = []
        for job in pendingJobs {
            do {
                try audioArtifacts.removeAudioJournal(jobID: job.id)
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
        let repository = try repositoryProvider.openRepository()
        let jobIDs = Set(try repository.listJobs(limit: Int.max).map(\.id))
        return try audioArtifacts.cleanupOrphanedAudioArtifacts(knownJobIDs: jobIDs)
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try repositoryProvider.openRepository().interruptOrphanedJobs(updatedAt: Date())
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        let repository = try repositoryProvider.openRepository()
        let activeHistoryJobIDs = try repository.activeHistoryJobIDs()
        return try repository.listRecoveryJobs().compactMap { job in
            let hasAudioJournal = try audioArtifacts.containsJournal(jobID: job.id)
            let hasActiveResult = activeHistoryJobIDs.contains(job.id)
            guard job.state != .completed || hasAudioJournal || hasActiveResult else { return nil }
            let attempts = try repository.listAttempts(jobID: job.id)
            guard let attempt = attempts.max(by: { $0.updatedAt < $1.updatedAt }) else { return nil }
            let hasActiveTranscript = attempt.configuration.pipelineVersion > 0 && hasActiveResult
            let canResumeTextProcessing = attempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
                && attempt.asrTranscript?.isEmpty == false
            let audioAvailable: Bool
            if hasAudioJournal {
                audioAvailable = try audioArtifacts.hasConfirmedAudio(
                    jobID: job.id,
                    sampleCount: attempt.checkpointOffset)
            } else {
                audioAvailable = false
            }
            guard job.state != .completed || audioAvailable || hasActiveTranscript || canResumeTextProcessing else {
                return nil
            }
            return RecoverableDictationSummary(
                id: job.id,
                createdAt: job.createdAt,
                state: job.state,
                modelID: attempt.configuration.modelID,
                languageCode: attempt.configuration.languageCode,
                confirmedSampleCount: attempt.checkpointOffset,
                hasConfirmedAudio: audioAvailable,
                canReprocessAudio: audioAvailable && attempt.configuration.hasCompleteReprocessingOptions,
                canResumeTextProcessing: canResumeTextProcessing,
                canReprocessText: hasActiveTranscript,
                failureMessage: attempt.failureMessage)
        }
    }

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] {
        try repositoryProvider.openRepository().listActiveHistoryResults().map { result in
            TranscriptHistoryEntry(
                id: result.jobID,
                createdAt: result.createdAt,
                text: result.transcript,
                languageCode: result.languageCode,
                mode: result.pipeline == .live ? "streaming" : "finalize",
                deliveryStatus: result.deliveryStatus,
                deliveryFailureDetail: result.deliveryFailureDetail)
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
        return try repositoryProvider.openRepository().importLegacyHistory(records)
    }

    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        lock.lock()
        defer { lock.unlock() }
        audioRetentionPolicy = policy
    }

    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws {
        let repository = try repositoryProvider.openRepository()
        let completedJobs = try repository.listCompletedAudioRetentionCandidates()
        var failures: [String] = []
        for job in completedJobs {
            guard let completedAt = job.activeResultCreatedAt else {
                failures.append("\(job.jobID.uuidString): abgeschlossener Job ohne aktive Ergebnisversion")
                continue
            }
            do {
                _ = try removeAudioJournalIfExpired(
                    jobID: job.jobID,
                    completedAt: completedAt,
                    fallbackPolicy: policy,
                    now: now)
            } catch {
                failures.append("\(job.jobID.uuidString): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else { throw DictationRuntimeError.audioRetentionCleanupFailed(failures) }
    }

    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        let now = Date()
        do {
            _ = try removeAudioJournalIfExpired(
                jobID: jobID,
                completedAt: now,
                fallbackPolicy: .immediately,
                now: now)
        } catch {
            onFailure(error)
        }
    }

    private func removeAudioJournalIfExpired(
        jobID: UUID,
        completedAt: Date,
        fallbackPolicy: AudioRetentionPolicy,
        now: Date
    ) throws -> Bool {
        let effectivePolicy = withLock { audioRetentionPolicy ?? fallbackPolicy }
        guard !effectivePolicy.retainsAudio(completedAt: completedAt, now: now) else {
            return false
        }
        try audioArtifacts.removeAudioJournal(jobID: jobID)
        return true
    }

    private func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }
}
