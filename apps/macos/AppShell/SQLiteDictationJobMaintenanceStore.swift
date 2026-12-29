import ASRCore
import Foundation
import JobPersistence
import SnippetCore

/// Owns startup recovery, history projection, retention, and deletion maintenance.
final class SQLiteDictationJobMaintenanceStore: DictationJobMaintenanceStoring, HistoryBrowsing, @unchecked Sendable {
    private let lock = NSLock()
    private let repositoryProvider: any DictationJobRepositoryProviding
    private let audioArtifacts: any AudioJournalArtifactAccessing
    private let historyFileURL: URL
    private let modelArtifactLocator: SpeechModelArtifactLocator
    private var audioRetentionPolicy: AudioRetentionPolicy?

    convenience init(
        repositoryProvider: any DictationJobRepositoryProviding,
        audioArtifacts: any AudioJournalArtifactAccessing,
        historyFileURL: URL
    ) {
        self.init(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: historyFileURL,
            modelArtifactLocator: SpeechModelArtifactLocator())
    }

    init(
        repositoryProvider: any DictationJobRepositoryProviding,
        audioArtifacts: any AudioJournalArtifactAccessing,
        historyFileURL: URL,
        modelArtifactLocator: SpeechModelArtifactLocator
    ) {
        self.repositoryProvider = repositoryProvider
        self.audioArtifacts = audioArtifacts
        self.historyFileURL = historyFileURL
        self.modelArtifactLocator = modelArtifactLocator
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
        let pendingJobIDs = try repository.listJobIDs(state: .deleting)
        var completedIDs: [UUID] = []
        var failures: [String] = []
        let removalFailures = audioArtifacts.removeAudioJournals(jobIDs: pendingJobIDs) { _ in true }
        for id in pendingJobIDs {
            if let error = removalFailures[id] {
                failures.append("\(id.uuidString): \(error.localizedDescription)")
                continue
            }
            do {
                try repository.deleteJob(id: id)
                completedIDs.append(id)
            } catch JobPersistenceError.notFound {
                completedIDs.append(id)
            } catch {
                failures.append("\(id.uuidString): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else { throw DictationRuntimeError.pendingDeletionCleanupFailed(failures) }
        return completedIDs
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        let repository = try repositoryProvider.openRepository()
        let jobIDs = try repository.listJobIDs()
        return try audioArtifacts.cleanupOrphanedAudioArtifacts(knownJobIDs: jobIDs)
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try repositoryProvider.openRepository().interruptOrphanedJobs(updatedAt: Date())
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        try recoveryPage(limit: -1, offset: 0)
    }

    func recoveryPage(limit: Int, offset: Int) throws -> [RecoverableDictationSummary] {
        let repository = try repositoryProvider.openRepository()
        var modelAvailabilityByIdentity: [ModelAvailabilityIdentity: ModelArtifactAvailability] = [:]
        // Visibility depends on files as well as SQL state. Scan in bounded batches
        // and apply the requested offset to visible summaries. Later pages rescan
        // preceding rows, so work grows with the offset and hidden rows.
        let batchSize = 100
        var databaseOffset = 0
        var visible: [RecoverableDictationSummary] = []
        var skipped = 0
        while limit < 0 || visible.count < limit {
            let rows = try repository.recoveryAttempts(limit: batchSize, offset: databaseOffset)
            let summaries: [RecoverableDictationSummary] = try rows.compactMap { job, attempt in
            let hasAudioJournal = try audioArtifacts.containsJournal(jobID: job.id)
            let hasActiveResult = job.activeResultRevisionID != nil
            guard job.state != .completed || hasAudioJournal || hasActiveResult else { return nil }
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
            let audioReprocessingUnavailableReason: AudioReprocessingUnavailableReason?
            if audioAvailable {
                if !attempt.configuration.hasCompleteReprocessingOptions {
                    audioReprocessingUnavailableReason = .missingASRConfiguration
                } else {
                    let identity = ModelAvailabilityIdentity(
                        providerID: attempt.configuration.modelProviderID,
                        modelID: attempt.configuration.modelID)
                    if let cachedAvailability = modelAvailabilityByIdentity[identity] {
                        audioReprocessingUnavailableReason = cachedAvailability.unavailableReason
                    } else {
                        let availability = speechModelAvailability(for: attempt.configuration)
                        modelAvailabilityByIdentity[identity] = availability
                        audioReprocessingUnavailableReason = availability.unavailableReason
                    }
                }
            } else {
                audioReprocessingUnavailableReason = nil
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
                canReprocessAudio: audioAvailable && audioReprocessingUnavailableReason == nil,
                canResumeTextProcessing: canResumeTextProcessing,
                canReprocessText: hasActiveTranscript,
                audioReprocessingUnavailableReason: audioReprocessingUnavailableReason,
                failureMessage: attempt.failureMessage)
            }
            for summary in summaries {
                if skipped < offset {
                    skipped += 1
                } else if limit < 0 || visible.count < limit {
                    visible.append(summary)
                }
            }
            if rows.count < batchSize { break }
            databaseOffset += rows.count
        }
        return visible
    }

    private func speechModelAvailability(
        for configuration: DictationConfigurationSnapshot
    ) -> ModelArtifactAvailability {
        guard let descriptor = LocalVoiceModelCatalog.model(
            id: configuration.modelID,
            includeParakeet: true),
              descriptor.providerID == configuration.modelProviderID else {
            return .unavailable(.modelNotInCatalog(modelID: configuration.modelID))
        }

        do {
            let modelURL = try modelArtifactLocator.resolveInstalledArtifact(for: descriptor)
            guard FileManager.default.fileExists(atPath: modelURL.path) else {
                return .unavailable(.modelArtifactMissing(modelID: configuration.modelID))
            }
            return .available
        } catch {
            return .unavailable(.modelArtifactResolutionFailed(
                modelID: configuration.modelID,
                detail: error.localizedDescription))
        }
    }

    private struct ModelAvailabilityIdentity: Hashable {
        let providerID: String
        let modelID: String
    }

    private enum ModelArtifactAvailability {
        case available
        case unavailable(AudioReprocessingUnavailableReason)

        var unavailableReason: AudioReprocessingUnavailableReason? {
            switch self {
            case .available: nil
            case .unavailable(let reason): reason
            }
        }
    }

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] {
        try historyPage(limit: -1, offset: 0, search: "")
    }

    func revisions(jobID: UUID) throws -> [DictationResultRevision] {
        try repositoryProvider.openRepository().resultRevisions(jobID: jobID)
    }

    func activate(jobID: UUID, revisionID: UUID) throws {
        try repositoryProvider.openRepository().activateResultRevision(jobID: jobID, revisionID: revisionID)
    }

    func retentionImpact(history: HistoryRetentionPolicy, audio: AudioRetentionPolicy, now: Date) throws -> RetentionImpact {
        let cutoff = history.retainedDays.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: now) }
        var expiredJobs = Set<UUID>()
        var expiredAudio = 0
        for candidate in try repositoryProvider.openRepository().listCompletedAudioRetentionCandidates() {
            guard let date = candidate.firstCompletedAt else { continue }
            if let cutoff, date < cutoff {
                expiredJobs.insert(candidate.jobID)
            } else if !audio.retainsAudio(completedAt: date, now: now),
                      try audioArtifacts.containsJournal(jobID: candidate.jobID) {
                expiredAudio += 1
            }
        }
        return RetentionImpact(expiredJobs: expiredJobs, additionalAudioCount: expiredAudio)
    }

    func historyPage(limit: Int, offset: Int, search: String) throws -> [TranscriptHistoryEntry] {
        try repositoryProvider.openRepository().historyPage(limit: limit, offset: offset, search: search).map { result in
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
        var completions: [UUID: Date] = [:]
        for job in completedJobs {
            guard let completedAt = job.firstCompletedAt else {
                failures.append("\(job.jobID.uuidString): abgeschlossener Job ohne aktive Ergebnisversion")
                continue
            }
            completions[job.jobID] = completedAt
        }
        let removalFailures = audioArtifacts.removeAudioJournals(jobIDs: completedJobs.map(\.jobID)) { id in
            guard let completedAt = completions[id] else { return false }
            let effectivePolicy = self.withLock { self.audioRetentionPolicy ?? policy }
            return !effectivePolicy.retainsAudio(completedAt: completedAt, now: now)
        }
        for job in completedJobs {
            if let error = removalFailures[job.jobID] {
                failures.append("\(job.jobID.uuidString): \(error.localizedDescription)")
            }
        }
        guard failures.isEmpty else { throw DictationRuntimeError.audioRetentionCleanupFailed(failures) }
    }

    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        let now = Date()
        do {
            guard let completion = try repositoryProvider.openRepository().completedAt(jobID: jobID) else { return }
            _ = try removeAudioJournalIfExpired(
                jobID: jobID,
                completedAt: completion,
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
