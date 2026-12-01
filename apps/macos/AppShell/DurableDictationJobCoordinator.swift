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

private final class AudioJournalAccessGate {
    let semaphore = DispatchSemaphore(value: 1)
    var users = 0
}

final class DurableDictationJobCoordinator: @unchecked Sendable {
    typealias AudioJournalFailureHandler = DictationAudioJournalFailureHandler

    private struct ActiveJob {
        let jobID: UUID
        let attemptID: UUID
        let sessionID: UUID
    }

    private let lock = NSLock()
    private let audioJournalBufferLock = NSLock()
    private let databaseURL: URL
    private let historyFileURL: URL
    private let processQueue: DispatchQueue
    private var audioJournalAccessGates: [UUID: AudioJournalAccessGate] = [:]
    let audioJournalDirectoryURL: URL
    private let audioJournalBatchSampleCount = 16_000

    private var repositoryValue: (any DictationJobRepository)?
    private var activeJobValue: ActiveJob?
    private var audioRetentionPolicy: AudioRetentionPolicy = .immediately
    private var audioJournalWriter: PCMJournalWriter?
    private var audioJournalBuffer: [Float] = []
    private var audioJournalFailure: PCMJournalWriterError?
    private var audioJournalFinishTask: Task<Void, Error>?
    private var journalFinishTask: Task<Void, Never>?
    private var journalFinishSessionID: UUID?

    init(
        databaseURL: URL,
        audioJournalDirectoryURL: URL,
        historyFileURL: URL,
        processQueue: DispatchQueue
    ) {
        self.databaseURL = databaseURL
        self.audioJournalDirectoryURL = audioJournalDirectoryURL
        self.historyFileURL = historyFileURL
        self.processQueue = processQueue
    }

    private func withLock<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }

    func openRepository() throws -> any DictationJobRepository {
        if let repository = withLock({ repositoryValue }) { return repository }
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        return withLock {
            if let existing = repositoryValue { return existing }
            repositoryValue = repository
            return repository
        }
    }

    var activeJob: ActiveDurableDictationJob? {
        withLock {
            guard let activeJobValue, let repositoryValue else { return nil }
            return ActiveDurableDictationJob(
                repository: repositoryValue,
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
        withLock { activeJobValue != nil || audioJournalWriter != nil }
    }

    var isAudioJournalOpen: Bool {
        withLock { audioJournalWriter != nil }
    }

    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping AudioJournalFailureHandler
    ) throws -> UUID {
        let repository = try openRepository()
        try SecurePersistence.ensureDirectory(audioJournalDirectoryURL)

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
            activeJobValue = ActiveJob(jobID: jobID, attemptID: attemptID, sessionID: sessionID)
            audioJournalFailure = nil
        }

        let journalURL = audioJournalURL(jobID: jobID)
        let writer = try PCMJournalWriter(
            fileURL: journalURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: audioJournalBatchSampleCount,
            checkpointHandler: { checkpoint in
                try repository.updateAudioCheckpoint(
                    attemptID: attemptID, sampleOffset: checkpoint.sampleOffset, updatedAt: Date())
            },
            failureHandler: { [weak self] error in
                self?.recordAudioJournalFailure(error, jobID: jobID, sessionID: sessionID, onFailure: onFailure)
            })
        withLock {
            audioJournalFinishTask = nil
            audioJournalWriter = writer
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
        guard FileManager.default.fileExists(atPath: audioJournalDirectoryURL.path) else { return 0 }
        let repository = try openRepository()
        let jobIDs = Set(try repository.listJobs(limit: Int.max).map(\.id))
        let files = try FileManager.default.contentsOfDirectory(
            at: audioJournalDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        var removedCount = 0

        for fileURL in files {
            switch fileURL.pathExtension.lowercased() {
            case "f32":
                let fileName = fileURL.deletingPathExtension().lastPathComponent
                guard let jobID = UUID(uuidString: fileName), !jobIDs.contains(jobID) else { continue }
                try FileManager.default.removeItem(at: fileURL)
                removedCount += 1
            case "wav":
                let fileName = fileURL.deletingPathExtension().lastPathComponent
                guard Self.isTemporaryFinalizationWAV(fileName) else { continue }
                try FileManager.default.removeItem(at: fileURL)
                removedCount += 1
            default:
                continue
            }
        }
        return removedCount
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try openRepository().interruptOrphanedJobs(updatedAt: Date())
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        let repository = try openRepository()
        let fileManager = FileManager.default
        let journalNames: Set<String>
        if fileManager.fileExists(atPath: audioJournalDirectoryURL.path) {
            journalNames = Set(try fileManager.contentsOfDirectory(atPath: audioJournalDirectoryURL.path))
        } else {
            journalNames = []
        }
        let activeHistoryJobIDs = try repository.activeHistoryJobIDs()
        return try repository.listRecoveryJobs().compactMap { job in
            let journalName = "\(job.id.uuidString).f32"
            let audioURL = audioJournalURL(jobID: job.id)
            let hasAudioJournal = journalNames.contains(journalName)
            let hasActiveResult = activeHistoryJobIDs.contains(job.id)
            guard job.state != .completed || hasAudioJournal || hasActiveResult else { return nil }
            let attempts = try repository.listAttempts(jobID: job.id)
            guard let attempt = attempts.max(by: { $0.updatedAt < $1.updatedAt }) else { return nil }
            let hasActiveTranscript = attempt.configuration.pipelineVersion > 0 && hasActiveResult
            let canResumeTextProcessing = attempt.checkpointStage == DictationProcessingCheckpointStage.asrComplete.rawValue
                && attempt.asrTranscript?.isEmpty == false
            let byteOffset = attempt.checkpointOffset.multipliedReportingOverflow(by: 4)
            let audioAvailable: Bool
            if !byteOffset.overflow, hasAudioJournal,
               let attributes = try? fileManager.attributesOfItem(atPath: audioURL.path),
               let fileSize = attributes[.size] as? NSNumber {
                audioAvailable = fileSize.int64Value >= byteOffset.partialValue && byteOffset.partialValue > 0
            } else {
                audioAvailable = false
            }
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
            }
        }
    }

    func audioJournalURL(jobID: UUID) -> URL {
        audioJournalDirectoryURL.appendingPathComponent("\(jobID.uuidString).f32", isDirectory: false)
    }

    func acquireAudioJournalReadLease(jobID: UUID) -> AudioJournalReadLease {
        let gate = withLock { () -> AudioJournalAccessGate in
            let gate = audioJournalAccessGates[jobID] ?? AudioJournalAccessGate()
            gate.users += 1
            audioJournalAccessGates[jobID] = gate
            return gate
        }
        gate.semaphore.wait()
        return AudioJournalReadLease { [weak self] in
            gate.semaphore.signal()
            self?.releaseAudioJournalAccessGate(gate, jobID: jobID)
        }
    }

    private func releaseAudioJournalAccessGate(_ gate: AudioJournalAccessGate, jobID: UUID) {
        withLock {
            guard audioJournalAccessGates[jobID] === gate else { return }
            gate.users -= 1
            if gate.users == 0 { audioJournalAccessGates.removeValue(forKey: jobID) }
        }
    }

    func appendAudio(sessionID: UUID, samples: [Float]) throws {
        let writer = withLock { () -> PCMJournalWriter? in
            guard activeJobValue?.sessionID == sessionID else { return nil }
            return audioJournalWriter
        }
        guard let writer else {
            throw PCMJournalWriterError.writerClosed
        }
        audioJournalBufferLock.lock()
        defer { audioJournalBufferLock.unlock() }
        var sourceOffset = 0
        while sourceOffset < samples.count {
            let availableCapacity = audioJournalBatchSampleCount - audioJournalBuffer.count
            let sampleCount = min(availableCapacity, samples.count - sourceOffset)
            let sourceEnd = sourceOffset + sampleCount
            audioJournalBuffer.append(contentsOf: samples[sourceOffset..<sourceEnd])
            sourceOffset = sourceEnd
            if audioJournalBuffer.count == audioJournalBatchSampleCount {
                try writer.enqueue(samples: audioJournalBuffer)
                audioJournalBuffer.removeAll(keepingCapacity: true)
            }
        }
    }

    func flushAudioJournalBuffer() throws {
        guard let writer = withLock({ audioJournalWriter }) else { return }
        audioJournalBufferLock.lock()
        defer { audioJournalBufferLock.unlock() }
        guard !audioJournalBuffer.isEmpty else { return }
        try writer.enqueue(samples: audioJournalBuffer)
        audioJournalBuffer.removeAll(keepingCapacity: true)
    }

    func clearAudioJournalBuffer() {
        audioJournalBufferLock.lock()
        defer { audioJournalBufferLock.unlock() }
        audioJournalBuffer.removeAll(keepingCapacity: true)
    }

    func finishAudioJournal() async throws {
        let task = withLock { () -> Task<Void, Error>? in
            if let audioJournalFinishTask { return audioJournalFinishTask }
            guard let writer = audioJournalWriter else { return nil }
            let task = Task { [self] in
                var failures: [String] = []
                do {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        processQueue.async { [self] in
                            do {
                                try flushAudioJournalBuffer()
                                continuation.resume()
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                } catch {
                    failures.append(error.localizedDescription)
                }
                do {
                    try await writer.finish()
                } catch {
                    failures.append(error.localizedDescription)
                }
                withLock {
                    if audioJournalWriter === writer { audioJournalWriter = nil }
                }
                if let journalFailure = withLock({ audioJournalFailure }),
                   !failures.contains(journalFailure.localizedDescription) {
                    failures.append(journalFailure.localizedDescription)
                }
                guard failures.isEmpty else {
                    throw NSError(
                        domain: "DictationRuntime.AudioJournal",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: " | ")])
                }
            }
            audioJournalFinishTask = task
            return task
        }
        try await task?.value
    }

    func finishAndClearSession(sessionID: UUID, onError: @escaping (Error) -> Void) {
        withLock {
            guard activeJobValue?.sessionID == sessionID,
                  journalFinishTask == nil else { return }
            journalFinishSessionID = sessionID
            journalFinishTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.withLock {
                        guard self.journalFinishSessionID == sessionID else { return }
                        if self.activeJobValue?.sessionID == sessionID {
                            self.activeJobValue = nil
                            self.audioJournalFailure = nil
                        }
                        self.journalFinishTask = nil
                        self.journalFinishSessionID = nil
                    }
                }
                do {
                    try await self.finishAudioJournal()
                } catch {
                    if self.withLock({ self.activeJobValue?.sessionID == sessionID }) {
                        onError(error)
                    }
                }
            }
        }
    }

    func waitForJournalFinish() async {
        let task = withLock { journalFinishTask }
        await task?.value
    }

    private func recordAudioJournalFailure(
        _ error: PCMJournalWriterError,
        jobID: UUID,
        sessionID: UUID,
        onFailure: AudioJournalFailureHandler
    ) {
        let belongsToCurrentJob = withLock { () -> Bool in
            guard activeJobValue?.jobID == jobID, activeJobValue?.sessionID == sessionID else { return false }
            audioJournalFailure = error
            return true
        }
        guard belongsToCurrentJob else { return }
        onFailure(error, jobID, sessionID)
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
        try removeAudioJournalThrowing(jobID: jobID)
    }

    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        applyAudioRetentionIfNeeded(jobID: jobID, onFailure: onFailure)
    }

    private func removeAudioJournalThrowing(jobID: UUID) throws {
        let lease = acquireAudioJournalReadLease(jobID: jobID)
        defer { lease.release() }
        let audioURL = audioJournalURL(jobID: jobID)
        do {
            try FileManager.default.removeItem(at: audioURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Repeated deletion is safe when cleanup has already removed the artifact.
        }
    }

    private static func isTemporaryFinalizationWAV(_ fileName: String) -> Bool {
        let jobIDEnd = fileName.index(fileName.startIndex, offsetBy: min(36, fileName.count))
        guard fileName.distance(from: fileName.startIndex, to: jobIDEnd) == 36,
              UUID(uuidString: String(fileName[..<jobIDEnd])) != nil
        else { return false }
        let suffix = fileName[jobIDEnd...]
        guard suffix.first == "-" else { return false }
        return UUID(uuidString: String(suffix.dropFirst())) != nil
    }
}
