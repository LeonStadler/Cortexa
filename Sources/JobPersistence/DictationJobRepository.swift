import Foundation
import SQLite3
import SnippetCore

public protocol DictationJobRepository: Sendable {
    func createJob(_ job: DictationJob) throws
    func createJobAndAttempt(job: DictationJob, attempt: DictationProcessingAttempt) throws
    func beginAttempt(_ attempt: DictationProcessingAttempt, updatedAt: Date) throws
    func job(id: UUID) throws -> DictationJob
    func listJobs(limit: Int) throws -> [DictationJob]
    func listJobIDs() throws -> Set<UUID>
    func listJobIDs(state: DictationJobState) throws -> [UUID]
    func listCompletedAudioRetentionCandidates() throws -> [CompletedAudioRetentionCandidate]
    func listRecoveryJobs() throws -> [DictationJob]
    func activeHistoryJobIDs() throws -> Set<UUID>
    func listActiveHistoryResults() throws -> [StoredHistoryResult]
    func interruptOrphanedJobs(updatedAt: Date) throws -> [UUID]
    func beginJobDeletion(id: UUID, updatedAt: Date) throws
    func updateJob(_ job: DictationJob) throws
    func createAttempt(_ attempt: DictationProcessingAttempt) throws
    func attempt(id: UUID) throws -> DictationProcessingAttempt
    func listAttempts(jobID: UUID) throws -> [DictationProcessingAttempt]
    func updateAttempt(_ attempt: DictationProcessingAttempt) throws
    func updateAudioCheckpoint(attemptID: UUID, sampleOffset: Int64, updatedAt: Date) throws
    func saveASRCheckpoint(
        attemptID: UUID,
        transcript: String,
        recognizedLanguageCode: String?,
        updatedAt: Date
    ) throws
    func transitionJobAndAttempt(jobID: UUID, attemptID: UUID, jobState: DictationJobState,
                                 attemptState: ProcessingAttemptState, checkpointStage: String?,
                                 failureMessage: String?, updatedAt: Date) throws
    func appendResultRevision(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date
    ) throws -> DictationResultRevision
    func appendPendingDeliveryResultRevision(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date
    ) throws -> DictationResultRevision
    func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?,
        updatedAt: Date
    ) throws
    func resultRevisions(jobID: UUID) throws -> [DictationResultRevision]
    func importLegacyHistory(_ records: [LegacyTranscriptRecord]) throws -> Int
    func didImportLegacyHistory() throws -> Bool
    func deleteJob(id: UUID) throws
}

public struct CompletedAudioRetentionCandidate: Equatable, Sendable {
    public let jobID: UUID
    public let activeResultCreatedAt: Date?

    public init(jobID: UUID, activeResultCreatedAt: Date?) {
        self.jobID = jobID
        self.activeResultCreatedAt = activeResultCreatedAt
    }
}

public final class SQLiteDictationJobRepository: DictationJobRepository, @unchecked Sendable {
    private let database: OpaquePointer
    private let databaseURL: URL
    private let lock = NSLock()

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try SecurePersistence.ensureParentDirectory(for: databaseURL)
        try SecurePersistence.hardenFileIfPresent(at: databaseURL)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "No database handle"
            if let handle { sqlite3_close(handle) }
            throw JobPersistenceError.database(code: result, message: message, operation: "open")
        }
        database = handle
        sqlite3_busy_timeout(handle, 5_000)

        do {
            try SecurePersistence.hardenFileIfPresent(at: databaseURL)
            try migrate()
        } catch {
            sqlite3_close(handle)
            throw error
        }
    }

    /// Creates a consistent SQLite snapshot, including committed WAL content, at a new path.
    public func backup(to destinationURL: URL) throws {
        try withLock {
            try SQLiteDatabaseSnapshot.copy(source: database, to: destinationURL)
        }
    }

    /// Explicitly checkpoints the WAL at maintenance boundaries; normal writes rely on SQLite autocheckpointing.
    public func checkpointWAL() throws {
        try withLock {
            var logFrameCount: Int32 = 0
            var checkpointedFrameCount: Int32 = 0
            let result = sqlite3_wal_checkpoint_v2(
                database,
                nil,
                SQLITE_CHECKPOINT_TRUNCATE,
                &logFrameCount,
                &checkpointedFrameCount)
            guard result == SQLITE_OK else {
                throw JobPersistenceError.database(
                    code: result,
                    message: String(cString: sqlite3_errmsg(database)),
                    operation: "checkpoint WAL (log frames: \(logFrameCount), checkpointed: \(checkpointedFrameCount))")
            }
        }
    }

    /// Restores a verified snapshot into a new path. Existing destinations are never overwritten.
    public static func restoreBackup(from sourceURL: URL, to destinationURL: URL) throws {
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw JobPersistenceError.invalidData(
                "Restore destination already exists: \(destinationURL.lastPathComponent).")
        }
        var source: OpaquePointer?
        let openResult = sqlite3_open_v2(sourceURL.path, &source, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        guard openResult == SQLITE_OK, let source else {
            let message = source.map { String(cString: sqlite3_errmsg($0)) } ?? "No backup database handle"
            if let source { sqlite3_close(source) }
            throw JobPersistenceError.database(
                code: openResult, message: message, operation: "open backup for restore")
        }
        defer { sqlite3_close(source) }
        try SQLiteDatabaseSnapshot.verify(source)
        try SQLiteDatabaseSnapshot.copy(source: source, to: destinationURL)
    }

    deinit {
        sqlite3_close(database)
    }

    public func createJob(_ job: DictationJob) throws {
        try withLock { try insertJob(job) }
    }

    public func createJobAndAttempt(job: DictationJob, attempt: DictationProcessingAttempt) throws {
        guard attempt.jobID == job.id else {
            throw JobPersistenceError.invalidData("The processing attempt must reference the job being created.")
        }

        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin job and attempt creation")
            do {
                try insertJob(job)
                try insertAttempt(attempt)
                try execute("COMMIT", operation: "commit job and attempt creation")
            } catch let operationError {
                do {
                    try execute("ROLLBACK", operation: "rollback job and attempt creation")
                } catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError)
                    )
                }
                throw operationError
            }
        }
    }

    public func beginAttempt(_ attempt: DictationProcessingAttempt, updatedAt: Date) throws {
        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin processing attempt")
            do {
                let updateJob = try prepare(
                    "UPDATE jobs SET updated_at = ?, state = ? WHERE id = ? AND state != ?")
                defer { sqlite3_finalize(updateJob) }
                sqlite3_bind_double(updateJob, 1, updatedAt.timeIntervalSince1970)
                try bind(DictationJobState.processing.rawValue, at: 2, to: updateJob, operation: "mark job processing")
                try bind(attempt.jobID.uuidString, at: 3, to: updateJob, operation: "find attempt job")
                try bind(
                    DictationJobState.deleting.rawValue, at: 4, to: updateJob,
                    operation: "reject processing a deleting job")
                try stepDone(updateJob, operation: "mark job processing")
                if sqlite3_changes(database) != 1 {
                    let existing = try prepare("SELECT state FROM jobs WHERE id = ?")
                    defer { sqlite3_finalize(existing) }
                    try bind(attempt.jobID.uuidString, at: 1, to: existing, operation: "verify attempt job")
                    let result = sqlite3_step(existing)
                    if result == SQLITE_ROW,
                       text(existing, column: 0) == DictationJobState.deleting.rawValue {
                        throw JobPersistenceError.invalidData(
                            "Diktat \(attempt.jobID.uuidString) wird gelöscht und kann nicht mehr verarbeitet werden.")
                    }
                    if result == SQLITE_DONE {
                        throw JobPersistenceError.notFound(entity: "job", id: attempt.jobID)
                    }
                    if result != SQLITE_ROW { throw databaseError("verify attempt job") }
                    throw JobPersistenceError.invalidData(
                        "Job \(attempt.jobID.uuidString) konnte nicht zur Verarbeitung übernommen werden.")
                }
                try insertAttempt(attempt)
                try execute("COMMIT", operation: "commit processing attempt")
            } catch let operationError {
                do {
                    try execute("ROLLBACK", operation: "rollback processing attempt")
                } catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError)
                    )
                }
                throw operationError
            }
        }
    }

    public func job(id: UUID) throws -> DictationJob {
        try withLock {
            let statement = try prepare("SELECT id, created_at, updated_at, state, active_result_revision_id FROM jobs WHERE id = ?")
            defer { sqlite3_finalize(statement) }
            try bind(id.uuidString, at: 1, to: statement, operation: "find job id")
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw JobPersistenceError.notFound(entity: "job", id: id)
            }
            return try decodeJob(statement)
        }
    }

    public func listJobs(limit: Int) throws -> [DictationJob] {
        guard limit > 0 else { throw JobPersistenceError.invalidData("Job list limit must be positive.") }
        return try withLock {
            let statement = try prepare("SELECT id, created_at, updated_at, state, active_result_revision_id FROM jobs ORDER BY created_at DESC, id LIMIT ?")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))
            var values: [DictationJob] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list jobs") }
                values.append(try decodeJob(statement))
            }
            return values
        }
    }

    public func listJobIDs() throws -> Set<UUID> {
        try withLock {
            let statement = try prepare("SELECT id FROM jobs")
            defer { sqlite3_finalize(statement) }
            var ids: Set<UUID> = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list job ids") }
                guard let id = uuid(statement, column: 0) else {
                    throw JobPersistenceError.invalidData("Malformed job ID row.")
                }
                ids.insert(id)
            }
            return ids
        }
    }

    public func listJobIDs(state: DictationJobState) throws -> [UUID] {
        try withLock {
            let statement = try prepare("SELECT id FROM jobs WHERE state = ? ORDER BY created_at DESC, id")
            defer { sqlite3_finalize(statement) }
            try bind(state.rawValue, at: 1, to: statement, operation: "filter job ids by state")
            var ids: [UUID] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list job ids by state") }
                guard let id = uuid(statement, column: 0) else {
                    throw JobPersistenceError.invalidData("Malformed job ID row for state \(state.rawValue).")
                }
                ids.append(id)
            }
            return ids
        }
    }

    public func updateJob(_ job: DictationJob) throws {
        try withLock {
            let statement = try prepare("UPDATE jobs SET updated_at = ?, state = ?, active_result_revision_id = ? WHERE id = ?")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 1, job.updatedAt.timeIntervalSince1970)
            try bind(job.state.rawValue, at: 2, to: statement, operation: "update job state")
            bind(job.activeResultRevisionID?.uuidString, at: 3, to: statement)
            try bind(job.id.uuidString, at: 4, to: statement, operation: "update job id")
            try stepDone(statement, operation: "update job")
            guard sqlite3_changes(database) == 1 else {
                throw JobPersistenceError.notFound(entity: "job", id: job.id)
            }
        }
    }

    public func listRecoveryJobs() throws -> [DictationJob] {
        try withLock {
            let statement = try prepare("""
                SELECT id, created_at, updated_at, state, active_result_revision_id FROM jobs
                WHERE state IN ('interrupted', 'failed', 'readyForReview', 'completed')
                ORDER BY created_at DESC, id
                """)
            defer { sqlite3_finalize(statement) }
            var jobs: [DictationJob] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list recovery jobs") }
                jobs.append(try decodeJob(statement))
            }
            return jobs
        }
    }

    /// Reads only the identifiers and completion timestamps needed by audio retention.
    /// A completed job without a valid active result remains visible with a nil timestamp.
    public func listCompletedAudioRetentionCandidates() throws -> [CompletedAudioRetentionCandidate] {
        try withLock {
            let statement = try prepare("""
                SELECT jobs.id, active_result.created_at
                FROM jobs
                LEFT JOIN result_revisions AS active_result
                    ON active_result.id = jobs.active_result_revision_id
                    AND active_result.job_id = jobs.id
                    AND active_result.is_active = 1
                WHERE jobs.state = 'completed'
                ORDER BY jobs.created_at DESC, jobs.id
                """)
            defer { sqlite3_finalize(statement) }
            var candidates: [CompletedAudioRetentionCandidate] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else {
                    throw databaseError("list completed audio-retention candidates")
                }
                guard let jobID = uuid(statement, column: 0) else {
                    throw JobPersistenceError.invalidData("Malformed completed audio-retention job id.")
                }
                let activeResultCreatedAt: Date?
                let timestampType = sqlite3_column_type(statement, 1)
                if timestampType == SQLITE_FLOAT || timestampType == SQLITE_INTEGER {
                    let timestamp = sqlite3_column_double(statement, 1)
                    activeResultCreatedAt = timestamp.isFinite
                        ? Date(timeIntervalSince1970: timestamp)
                        : nil
                } else {
                    activeResultCreatedAt = nil
                }
                candidates.append(CompletedAudioRetentionCandidate(
                    jobID: jobID,
                    activeResultCreatedAt: activeResultCreatedAt))
            }
            return candidates
        }
    }

    public func activeHistoryJobIDs() throws -> Set<UUID> {
        try withLock {
            let statement = try prepare("""
                SELECT jobs.id FROM jobs JOIN result_revisions
                    ON result_revisions.id = jobs.active_result_revision_id
                    AND result_revisions.job_id = jobs.id AND result_revisions.is_active = 1
                WHERE jobs.state != 'deleting'
                """)
            defer { sqlite3_finalize(statement) }
            var ids = Set<UUID>()
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW, let id = uuid(statement, column: 0) else {
                    throw JobPersistenceError.invalidData("Malformed active history job id.")
                }
                ids.insert(id)
            }
            return ids
        }
    }

    public func listActiveHistoryResults() throws -> [StoredHistoryResult] {
        try withLock {
            let statement = try prepare("""
                SELECT jobs.id, result_revisions.created_at, result_revisions.transcript,
                       attempts.pipeline, attempts.config_snapshot,
                       result_revisions.delivery_status, result_revisions.delivery_failure_detail
                FROM jobs JOIN result_revisions
                    ON result_revisions.id = jobs.active_result_revision_id
                    AND result_revisions.job_id = jobs.id AND result_revisions.is_active = 1
                LEFT JOIN attempts ON attempts.id = result_revisions.attempt_id
                WHERE jobs.state != 'deleting'
                ORDER BY jobs.created_at DESC, jobs.id
                """)
            defer { sqlite3_finalize(statement) }
            var entries: [StoredHistoryResult] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list active history results") }
                guard let id = uuid(statement, column: 0), let transcript = text(statement, column: 2) else {
                    throw JobPersistenceError.invalidData("Ungültiges History-Ergebnis in der Datenbank.")
                }
                let pipeline: DictationPipeline?
                if let pipelineValue = text(statement, column: 3) {
                    guard let decoded = DictationPipeline(rawValue: pipelineValue) else {
                        throw JobPersistenceError.invalidData("Ungültige Pipeline im History-Ergebnis.")
                    }
                    pipeline = decoded
                } else {
                    pipeline = nil
                }
                let language: String
                if let data = blob(statement, column: 4) {
                    language = try JSONDecoder().decode(DictationConfigurationSnapshot.self, from: data).languageCode
                } else {
                    language = "auto"
                }
                guard let deliveryStatusRaw = text(statement, column: 5),
                      let deliveryStatus = DictationDeliveryStatus(rawValue: deliveryStatusRaw) else {
                    throw JobPersistenceError.invalidData("Ungültiger Zustellstatus im History-Ergebnis.")
                }
                entries.append(StoredHistoryResult(
                    jobID: id, createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                    transcript: transcript, languageCode: language, pipeline: pipeline,
                    deliveryStatus: deliveryStatus, deliveryFailureDetail: text(statement, column: 6)))
            }
            return entries
        }
    }

    public func interruptOrphanedJobs(updatedAt: Date) throws -> [UUID] {
        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin interrupted job recovery")
            do {
                let query = try prepare("""
                    SELECT id FROM jobs WHERE state IN ('capturing', 'processing')
                    OR (state = 'interrupted' AND EXISTS
                        (SELECT 1 FROM attempts WHERE attempts.job_id = jobs.id AND state IN ('running', 'queued')))
                    ORDER BY created_at DESC, id
                    """)
                defer { sqlite3_finalize(query) }
                var ids: [UUID] = []
                while true {
                    let result = sqlite3_step(query)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW, let id = uuid(query, column: 0) else {
                        throw JobPersistenceError.invalidData("Ungültige Job-ID beim Wiederherstellen.")
                    }
                    ids.append(id)
                }
                let attempts = try prepare("""
                    UPDATE attempts SET state = 'interrupted', updated_at = MAX(updated_at, ?)
                    WHERE state IN ('running', 'queued') AND job_id IN
                        (SELECT id FROM jobs WHERE state IN ('capturing', 'processing', 'interrupted'))
                    """)
                defer { sqlite3_finalize(attempts) }
                sqlite3_bind_double(attempts, 1, updatedAt.timeIntervalSince1970)
                try stepDone(attempts, operation: "interrupt orphaned attempts")
                let jobs = try prepare("""
                    UPDATE jobs SET state = 'interrupted', updated_at = MAX(updated_at, ?)
                    WHERE state IN ('capturing', 'processing')
                    """)
                defer { sqlite3_finalize(jobs) }
                sqlite3_bind_double(jobs, 1, updatedAt.timeIntervalSince1970)
                try stepDone(jobs, operation: "interrupt orphaned jobs")
                try execute("COMMIT", operation: "commit interrupted job recovery")
                return ids
            } catch let operationError {
                do { try execute("ROLLBACK", operation: "rollback interrupted job recovery") }
                catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError))
                }
                throw operationError
            }
        }
    }

    public func beginJobDeletion(id: UUID, updatedAt: Date) throws {
        try withLock {
            try removeSchemaMigrationBackups()
            let statement = try prepare("UPDATE jobs SET state = ?, updated_at = ? WHERE id = ? AND state != ?")
            defer { sqlite3_finalize(statement) }
            try bind(DictationJobState.deleting.rawValue, at: 1, to: statement, operation: "mark job deleting")
            sqlite3_bind_double(statement, 2, updatedAt.timeIntervalSince1970)
            try bind(id.uuidString, at: 3, to: statement, operation: "mark job deleting id")
            try bind(DictationJobState.deleting.rawValue, at: 4, to: statement, operation: "check job deletion state")
            try stepDone(statement, operation: "mark job deleting")
            if sqlite3_changes(database) == 1 { return }

            let existing = try prepare("SELECT state FROM jobs WHERE id = ?")
            defer { sqlite3_finalize(existing) }
            try bind(id.uuidString, at: 1, to: existing, operation: "verify deleting job")
            let result = sqlite3_step(existing)
            if result == SQLITE_ROW, text(existing, column: 0) == DictationJobState.deleting.rawValue { return }
            if result == SQLITE_DONE { throw JobPersistenceError.notFound(entity: "job", id: id) }
            if result != SQLITE_ROW { throw databaseError("verify deleting job") }
            throw JobPersistenceError.invalidData("Job \(id.uuidString) could not enter deletion state.")
        }
    }

    public func createAttempt(_ attempt: DictationProcessingAttempt) throws {
        try withLock { try insertAttempt(attempt) }
    }

    public func attempt(id: UUID) throws -> DictationProcessingAttempt {
        try withLock {
            let statement = try prepare("SELECT id, job_id, pipeline, state, config_snapshot, created_at, updated_at, checkpoint_stage, checkpoint_offset, failure_message, asr_transcript, recognized_language_code FROM attempts WHERE id = ?")
            defer { sqlite3_finalize(statement) }
            try bind(id.uuidString, at: 1, to: statement, operation: "find attempt id")
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw JobPersistenceError.notFound(entity: "attempt", id: id)
            }
            return try decodeAttempt(statement)
        }
    }

    public func listAttempts(jobID: UUID) throws -> [DictationProcessingAttempt] {
        try withLock {
            let statement = try prepare("SELECT id, job_id, pipeline, state, config_snapshot, created_at, updated_at, checkpoint_stage, checkpoint_offset, failure_message, asr_transcript, recognized_language_code FROM attempts WHERE job_id = ? ORDER BY created_at, id")
            defer { sqlite3_finalize(statement) }
            try bind(jobID.uuidString, at: 1, to: statement, operation: "list attempts for job")
            var values: [DictationProcessingAttempt] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list attempts") }
                values.append(try decodeAttempt(statement))
            }
            return values
        }
    }

    public func updateAttempt(_ attempt: DictationProcessingAttempt) throws {
        try withLock {
            let statement = try prepare("""
                UPDATE attempts SET state = ?, updated_at = MAX(updated_at, ?),
                    checkpoint_stage = CASE WHEN checkpoint_stage = ? THEN checkpoint_stage ELSE ? END,
                    checkpoint_offset = CASE WHEN checkpoint_stage = ? THEN checkpoint_offset ELSE ? END,
                    failure_message = ?,
                    asr_transcript = COALESCE(?, asr_transcript),
                    recognized_language_code = COALESCE(?, recognized_language_code)
                WHERE id = ?
                """)
            defer { sqlite3_finalize(statement) }
            try bind(attempt.state.rawValue, at: 1, to: statement, operation: "update attempt state")
            sqlite3_bind_double(statement, 2, attempt.updatedAt.timeIntervalSince1970)
            try bind(DictationProcessingCheckpointStage.asrComplete.rawValue, at: 3, to: statement, operation: "preserve ASR checkpoint stage")
            bind(attempt.checkpointStage, at: 4, to: statement)
            try bind(DictationProcessingCheckpointStage.asrComplete.rawValue, at: 5, to: statement, operation: "preserve ASR checkpoint offset")
            sqlite3_bind_int64(statement, 6, attempt.checkpointOffset)
            bind(attempt.failureMessage, at: 7, to: statement)
            bind(attempt.asrTranscript, at: 8, to: statement)
            bind(attempt.recognizedLanguageCode, at: 9, to: statement)
            try bind(attempt.id.uuidString, at: 10, to: statement, operation: "update attempt id")
            try stepDone(statement, operation: "update attempt")
            guard sqlite3_changes(database) == 1 else {
                throw JobPersistenceError.notFound(entity: "attempt", id: attempt.id)
            }
        }
    }

    public func updateAudioCheckpoint(attemptID: UUID, sampleOffset: Int64, updatedAt: Date) throws {
        guard sampleOffset >= 0 else {
            throw JobPersistenceError.invalidData("Audio checkpoint offset must not be negative.")
        }
        try withLock {
            let statement = try prepare("""
                UPDATE attempts SET checkpoint_stage = 'audio', checkpoint_offset = ?,
                    updated_at = MAX(updated_at, ?)
                WHERE id = ? AND checkpoint_offset <= ?
                    AND COALESCE(checkpoint_stage, '') != ?
                    AND EXISTS (SELECT 1 FROM jobs WHERE jobs.id = attempts.job_id AND jobs.state != 'deleting')
                """)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, sampleOffset)
            sqlite3_bind_double(statement, 2, updatedAt.timeIntervalSince1970)
            try bind(attemptID.uuidString, at: 3, to: statement, operation: "checkpoint attempt id")
            sqlite3_bind_int64(statement, 4, sampleOffset)
            try bind(DictationProcessingCheckpointStage.asrComplete.rawValue, at: 5, to: statement, operation: "protect ASR checkpoint stage")
            try stepDone(statement, operation: "update audio checkpoint")
            guard sqlite3_changes(database) == 1 else {
                throw JobPersistenceError.invalidData("Audio checkpoint rejected for attempt \(attemptID.uuidString).")
            }
        }
    }

    public func saveASRCheckpoint(
        attemptID: UUID,
        transcript: String,
        recognizedLanguageCode: String?,
        updatedAt: Date
    ) throws {
        try withLock {
            let statement = try prepare("""
                UPDATE attempts
                SET checkpoint_stage = ?, asr_transcript = ?, recognized_language_code = ?,
                    updated_at = MAX(updated_at, ?)
                WHERE id = ? AND state = ?
                    AND EXISTS (
                        SELECT 1 FROM jobs WHERE jobs.id = attempts.job_id AND jobs.state != ?
                    )
                """)
            defer { sqlite3_finalize(statement) }
            try bind(DictationProcessingCheckpointStage.asrComplete.rawValue, at: 1, to: statement, operation: "set ASR checkpoint stage")
            try bind(transcript, at: 2, to: statement, operation: "save ASR transcript")
            bind(recognizedLanguageCode, at: 3, to: statement)
            sqlite3_bind_double(statement, 4, updatedAt.timeIntervalSince1970)
            try bind(attemptID.uuidString, at: 5, to: statement, operation: "save ASR checkpoint attempt id")
            try bind(ProcessingAttemptState.running.rawValue, at: 6, to: statement, operation: "save ASR checkpoint state")
            try bind(DictationJobState.deleting.rawValue, at: 7, to: statement, operation: "reject deleting job checkpoint")
            try stepDone(statement, operation: "save ASR checkpoint")
            guard sqlite3_changes(database) == 1 else {
                throw JobPersistenceError.invalidData("ASR checkpoint rejected for attempt \(attemptID.uuidString).")
            }
        }
    }

    public func transitionJobAndAttempt(
        jobID: UUID, attemptID: UUID, jobState: DictationJobState,
        attemptState: ProcessingAttemptState, checkpointStage: String?,
        failureMessage: String?, updatedAt: Date
    ) throws {
        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin job and attempt transition")
            do {
                let job = try prepare("UPDATE jobs SET state = ?, updated_at = MAX(updated_at, ?) WHERE id = ?")
                defer { sqlite3_finalize(job) }
                try bind(jobState.rawValue, at: 1, to: job, operation: "transition job state")
                sqlite3_bind_double(job, 2, updatedAt.timeIntervalSince1970)
                try bind(jobID.uuidString, at: 3, to: job, operation: "transition job id")
                try stepDone(job, operation: "transition job")
                guard sqlite3_changes(database) == 1 else {
                    throw JobPersistenceError.notFound(entity: "job", id: jobID)
                }
                let attempt = try prepare("""
                    UPDATE attempts SET state = ?, updated_at = MAX(updated_at, ?),
                        checkpoint_stage = CASE
                            WHEN checkpoint_stage = ? THEN checkpoint_stage
                            ELSE COALESCE(?, checkpoint_stage)
                        END,
                        failure_message = ?
                    WHERE id = ? AND job_id = ?
                    """)
                defer { sqlite3_finalize(attempt) }
                try bind(attemptState.rawValue, at: 1, to: attempt, operation: "transition attempt state")
                sqlite3_bind_double(attempt, 2, updatedAt.timeIntervalSince1970)
                try bind(DictationProcessingCheckpointStage.asrComplete.rawValue, at: 3, to: attempt, operation: "preserve ASR checkpoint stage")
                bind(checkpointStage, at: 4, to: attempt)
                bind(failureMessage, at: 5, to: attempt)
                try bind(attemptID.uuidString, at: 6, to: attempt, operation: "transition attempt id")
                try bind(jobID.uuidString, at: 7, to: attempt, operation: "transition attempt job id")
                try stepDone(attempt, operation: "transition attempt")
                guard sqlite3_changes(database) == 1 else {
                    throw JobPersistenceError.notFound(entity: "attempt for job", id: attemptID)
                }
                try execute("COMMIT", operation: "commit job and attempt transition")
            } catch let operationError {
                do {
                    try execute("ROLLBACK", operation: "rollback job and attempt transition")
                } catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError))
                }
                throw operationError
            }
        }
    }

    public func appendResultRevision(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date
    ) throws -> DictationResultRevision {
        try appendResultRevision(
            jobID: jobID,
            attemptID: attemptID,
            transcript: transcript,
            createdAt: createdAt,
            deliveryStatus: .notRequested)
    }

    public func appendPendingDeliveryResultRevision(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date
    ) throws -> DictationResultRevision {
        try appendResultRevision(
            jobID: jobID,
            attemptID: attemptID,
            transcript: transcript,
            createdAt: createdAt,
            deliveryStatus: .pending)
    }

    private func appendResultRevision(
        jobID: UUID,
        attemptID: UUID,
        transcript: String,
        createdAt: Date,
        deliveryStatus: DictationDeliveryStatus
    ) throws -> DictationResultRevision {
        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin result revision")
            do {
                let attemptStatement = try prepare("SELECT job_id FROM attempts WHERE id = ?")
                defer { sqlite3_finalize(attemptStatement) }
                try bind(attemptID.uuidString, at: 1, to: attemptStatement, operation: "find result attempt")
                guard sqlite3_step(attemptStatement) == SQLITE_ROW,
                      let storedJobID = text(attemptStatement, column: 0), storedJobID == jobID.uuidString else {
                    throw JobPersistenceError.notFound(entity: "attempt for job", id: attemptID)
                }

                let versionStatement = try prepare("SELECT COALESCE(MAX(version), 0) + 1 FROM result_revisions WHERE job_id = ?")
                try bind(jobID.uuidString, at: 1, to: versionStatement, operation: "find next result version")
                guard sqlite3_step(versionStatement) == SQLITE_ROW else {
                    sqlite3_finalize(versionStatement)
                    throw databaseError("find next result version")
                }
                let version = Int(sqlite3_column_int64(versionStatement, 0))
                sqlite3_finalize(versionStatement)

                let deactivateStatement = try prepare(
                    "UPDATE result_revisions SET is_active = 0 WHERE job_id = ? AND is_active = 1"
                )
                defer { sqlite3_finalize(deactivateStatement) }
                try bind(jobID.uuidString, at: 1, to: deactivateStatement, operation: "deactivate prior result")
                try stepDone(deactivateStatement, operation: "deactivate prior result")

                let revisionID = UUID()
                let insertStatement = try prepare("INSERT INTO result_revisions(id, job_id, attempt_id, version, transcript, created_at, is_active, delivery_status, delivery_failure_detail) VALUES (?, ?, ?, ?, ?, ?, 1, ?, NULL)")
                defer { sqlite3_finalize(insertStatement) }
                try bind(revisionID.uuidString, at: 1, to: insertStatement, operation: "insert revision id")
                try bind(jobID.uuidString, at: 2, to: insertStatement, operation: "insert revision job id")
                try bind(attemptID.uuidString, at: 3, to: insertStatement, operation: "insert revision attempt id")
                sqlite3_bind_int64(insertStatement, 4, Int64(version))
                try bind(transcript, at: 5, to: insertStatement, operation: "insert result text")
                sqlite3_bind_double(insertStatement, 6, createdAt.timeIntervalSince1970)
                try bind(deliveryStatus.rawValue, at: 7, to: insertStatement, operation: "insert delivery status")
                try stepDone(insertStatement, operation: "insert result revision")

                let updateJob = try prepare("UPDATE jobs SET state = ?, updated_at = ?, active_result_revision_id = ? WHERE id = ?")
                defer { sqlite3_finalize(updateJob) }
                try bind(DictationJobState.completed.rawValue, at: 1, to: updateJob, operation: "complete result job")
                sqlite3_bind_double(updateJob, 2, createdAt.timeIntervalSince1970)
                try bind(revisionID.uuidString, at: 3, to: updateJob, operation: "set active revision")
                try bind(jobID.uuidString, at: 4, to: updateJob, operation: "complete job id")
                try stepDone(updateJob, operation: "complete result job")
                guard sqlite3_changes(database) == 1 else {
                    throw JobPersistenceError.notFound(entity: "job", id: jobID)
                }

                let updateAttempt = try prepare("UPDATE attempts SET state = ?, updated_at = ?, failure_message = NULL, asr_transcript = NULL, recognized_language_code = NULL WHERE id = ? AND job_id = ?")
                defer { sqlite3_finalize(updateAttempt) }
                try bind(ProcessingAttemptState.succeeded.rawValue, at: 1, to: updateAttempt, operation: "complete result attempt")
                sqlite3_bind_double(updateAttempt, 2, createdAt.timeIntervalSince1970)
                try bind(attemptID.uuidString, at: 3, to: updateAttempt, operation: "complete result attempt id")
                try bind(jobID.uuidString, at: 4, to: updateAttempt, operation: "complete result attempt job id")
                try stepDone(updateAttempt, operation: "complete result attempt")
                guard sqlite3_changes(database) == 1 else {
                    throw JobPersistenceError.notFound(entity: "attempt for job", id: attemptID)
                }

                let clearCheckpoints = try prepare(
                    "UPDATE attempts SET asr_transcript = NULL, recognized_language_code = NULL WHERE job_id = ?"
                )
                defer { sqlite3_finalize(clearCheckpoints) }
                try bind(jobID.uuidString, at: 1, to: clearCheckpoints, operation: "clear superseded ASR checkpoints")
                try stepDone(clearCheckpoints, operation: "clear superseded ASR checkpoints")

                try execute("COMMIT", operation: "commit result revision")
                return DictationResultRevision(
                    id: revisionID,
                    jobID: jobID,
                    attemptID: attemptID,
                    version: version,
                    transcript: transcript,
                    createdAt: createdAt,
                    isActive: true,
                    deliveryStatus: deliveryStatus,
                    deliveryFailureDetail: nil
                )
            } catch let operationError {
                do {
                    try execute("ROLLBACK", operation: "rollback result revision")
                } catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError)
                    )
                }
                throw operationError
            }
        }
    }

    public func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?,
        updatedAt: Date
    ) throws {
        guard status != .unknown, status != .pending else {
            throw JobPersistenceError.invalidData("Ein Zustellversuch kann nicht mit \(status.rawValue) abgeschlossen werden.")
        }
        if status != .failed && failureDetail != nil {
            throw JobPersistenceError.invalidData("Fehlerdetails sind nur für fehlgeschlagene Zustellung zulässig.")
        }

        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin delivery status finalization")
            do {
                let query = try prepare("SELECT delivery_status, delivery_failure_detail FROM result_revisions WHERE id = ?")
                defer { sqlite3_finalize(query) }
                try bind(revisionID.uuidString, at: 1, to: query, operation: "find delivery revision")
                guard sqlite3_step(query) == SQLITE_ROW,
                      let currentRaw = text(query, column: 0),
                      let current = DictationDeliveryStatus(rawValue: currentRaw) else {
                    throw JobPersistenceError.notFound(entity: "result revision", id: revisionID)
                }
                let currentDetail = text(query, column: 1)
                if current == status && currentDetail == failureDetail {
                    try execute("COMMIT", operation: "finish idempotent delivery status finalization")
                    return
                }
                guard current == .pending else {
                    throw JobPersistenceError.idempotencyConflict(entity: "delivery status", id: revisionID)
                }
                let update = try prepare("UPDATE result_revisions SET delivery_status = ?, delivery_failure_detail = ? WHERE id = ? AND delivery_status = 'pending'")
                defer { sqlite3_finalize(update) }
                try bind(status.rawValue, at: 1, to: update, operation: "set final delivery status")
                if let failureDetail {
                    try bind(failureDetail, at: 2, to: update, operation: "set delivery failure detail")
                } else {
                    sqlite3_bind_null(update, 2)
                }
                try bind(revisionID.uuidString, at: 3, to: update, operation: "update delivery revision")
                try stepDone(update, operation: "finalize delivery status")
                guard sqlite3_changes(database) == 1 else {
                    throw JobPersistenceError.idempotencyConflict(entity: "delivery status", id: revisionID)
                }
                let touchJob = try prepare("UPDATE jobs SET updated_at = MAX(updated_at, ?) WHERE id = (SELECT job_id FROM result_revisions WHERE id = ?)")
                defer { sqlite3_finalize(touchJob) }
                sqlite3_bind_double(touchJob, 1, updatedAt.timeIntervalSince1970)
                try bind(revisionID.uuidString, at: 2, to: touchJob, operation: "update delivery job timestamp")
                try stepDone(touchJob, operation: "update delivery job timestamp")
                try execute("COMMIT", operation: "commit delivery status finalization")
            } catch let operationError {
                do {
                    try execute("ROLLBACK", operation: "rollback delivery status finalization")
                } catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError))
                }
                throw operationError
            }
        }
    }

    public func resultRevisions(jobID: UUID) throws -> [DictationResultRevision] {
        try withLock {
            let statement = try prepare("SELECT id, job_id, attempt_id, version, transcript, created_at, is_active, delivery_status, delivery_failure_detail FROM result_revisions WHERE job_id = ? ORDER BY version")
            defer { sqlite3_finalize(statement) }
            try bind(jobID.uuidString, at: 1, to: statement, operation: "find result job id")
            var values: [DictationResultRevision] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw databaseError("list result revisions") }
                guard let id = uuid(statement, column: 0), let relatedJob = uuid(statement, column: 1),
                      let attemptID = uuid(statement, column: 2), let transcript = text(statement, column: 4) else {
                    throw JobPersistenceError.invalidData("Malformed result revision row.")
                }
                guard let deliveryStatusRaw = text(statement, column: 7),
                      let deliveryStatus = DictationDeliveryStatus(rawValue: deliveryStatusRaw) else {
                    throw JobPersistenceError.invalidData("Malformed delivery status in result revision row.")
                }
                values.append(DictationResultRevision(
                    id: id, jobID: relatedJob, attemptID: attemptID,
                    version: Int(sqlite3_column_int64(statement, 3)), transcript: transcript,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
                    isActive: sqlite3_column_int(statement, 6) == 1,
                    deliveryStatus: deliveryStatus,
                    deliveryFailureDetail: text(statement, column: 8)
                ))
            }
            return values
        }
    }

    /// Imports the pre-SQLite JSON history as completed, text-only jobs in one transaction.
    /// IDs are preserved, and the transaction marker makes retries idempotent.
    public func importLegacyHistory(_ records: [LegacyTranscriptRecord]) throws -> Int {
        try withLock {
            try execute("BEGIN IMMEDIATE", operation: "begin legacy history import")
            do {
                if try legacyHistoryImportExists() {
                    for record in records {
                        try validatePreviouslyImportedLegacyTranscript(record)
                    }
                    try execute("COMMIT", operation: "verify legacy history import")
                    return 0
                }
                var importedCount = 0
                for record in records {
                    if try insertLegacyTranscript(record) { importedCount += 1 }
                }
                let marker = try prepare("INSERT INTO completed_imports(name, completed_at, record_count) VALUES (?, ?, ?)")
                defer { sqlite3_finalize(marker) }
                try bind("macos-transcript-history-v1", at: 1, to: marker, operation: "record legacy import")
                sqlite3_bind_double(marker, 2, Date().timeIntervalSince1970)
                sqlite3_bind_int64(marker, 3, Int64(importedCount))
                try stepDone(marker, operation: "record legacy import")
                try execute("COMMIT", operation: "commit legacy history import")
                return importedCount
            } catch let operationError {
                do {
                    try execute("ROLLBACK", operation: "rollback legacy history import")
                } catch let rollbackError {
                    throw JobPersistenceError.transactionRollbackFailed(
                        originalError: String(describing: operationError),
                        rollbackError: String(describing: rollbackError)
                    )
                }
                throw operationError
            }
        }
    }

    public func didImportLegacyHistory() throws -> Bool {
        try withLock { try legacyHistoryImportExists() }
    }

    public func deleteJob(id: UUID) throws {
        try withLock {
            let existingState = try {
                let validation = try prepare("SELECT state FROM jobs WHERE id = ?")
                defer { sqlite3_finalize(validation) }
                try bind(id.uuidString, at: 1, to: validation, operation: "validate job deletion state")
                let validationResult = sqlite3_step(validation)
                if validationResult == SQLITE_DONE { throw JobPersistenceError.notFound(entity: "job", id: id) }
                guard validationResult == SQLITE_ROW, let state = text(validation, column: 0) else {
                    throw databaseError("validate job deletion state")
                }
                return state
            }()
            guard existingState == DictationJobState.deleting.rawValue else {
                throw JobPersistenceError.invalidData(
                    "Job \(id.uuidString) cannot be deleted while in state '\(existingState)'; begin deletion first."
                )
            }

            try removeSchemaMigrationBackups()
            let statement = try prepare("DELETE FROM jobs WHERE id = ? AND state = ?")
            defer { sqlite3_finalize(statement) }
            try bind(id.uuidString, at: 1, to: statement, operation: "delete job id")
            try bind(DictationJobState.deleting.rawValue, at: 2, to: statement, operation: "require deletion state")
            try stepDone(statement, operation: "delete job")
            guard sqlite3_changes(database) == 1 else {
                let existing = try prepare("SELECT state FROM jobs WHERE id = ?")
                defer { sqlite3_finalize(existing) }
                try bind(id.uuidString, at: 1, to: existing, operation: "verify job deletion state")
                let result = sqlite3_step(existing)
                if result == SQLITE_DONE { throw JobPersistenceError.notFound(entity: "job", id: id) }
                guard result == SQLITE_ROW, let state = text(existing, column: 0) else {
                    throw databaseError("verify job deletion state")
                }
                throw JobPersistenceError.invalidData(
                    "Job \(id.uuidString) cannot be deleted while in state '\(state)'; begin deletion first."
                )
            }
        }
    }

    private func migrate() throws {
        try withLock {
            var version = try { () throws -> Int in
                let statement = try prepare("PRAGMA user_version")
                defer { sqlite3_finalize(statement) }
                guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseError("read schema version") }
                return Int(sqlite3_column_int(statement, 0))
            }()
            guard version <= 8 else {
                throw JobPersistenceError.invalidData("Database schema version \(version) is newer than this app supports.")
            }
            try verifyDatabaseIntegrity()
            try sanitizeExistingSchemaMigrationBackups()
            try execute("PRAGMA foreign_keys = ON", operation: "enable foreign keys")
            try verifyForeignKeyIntegrity()

            if version > 0 && version < 8 {
                let directory = schemaMigrationBackupDirectory()
                let backupURL = directory.appendingPathComponent("schema-v\(version)-\(UUID().uuidString).sqlite")
                let pendingBackupURL = backupURL.appendingPathExtension("pending")
                do {
                    try SQLiteDatabaseSnapshot.copy(source: database, to: pendingBackupURL)
                    try SQLiteDatabaseSnapshot.removePersistedPromptContexts(from: pendingBackupURL)
                    try removeSchemaMigrationBackupSidecars(at: pendingBackupURL)
                    try FileManager.default.moveItem(at: pendingBackupURL, to: backupURL)
                    try SecurePersistence.hardenFileIfPresent(at: backupURL)
                } catch let backupError {
                    do {
                        try removeSchemaMigrationBackupArtifacts(at: pendingBackupURL)
                        try removeSchemaMigrationBackupArtifacts(at: backupURL)
                    } catch let cleanupError {
                        throw JobPersistenceError.invalidData(
                            "SQLite-Sicherung fehlgeschlagen: \(backupError.localizedDescription); unvollständige Sicherung konnte nicht entfernt werden: \(cleanupError.localizedDescription)")
                    }
                    throw backupError
                }
            }
            try execute("PRAGMA journal_mode = WAL", operation: "enable WAL")
            try execute("PRAGMA synchronous = FULL", operation: "set synchronous mode")

            if version == 0 {
                try execute("""
                    BEGIN IMMEDIATE;
                    CREATE TABLE jobs (
                        id TEXT PRIMARY KEY NOT NULL,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL,
                        state TEXT NOT NULL CHECK(state IN ('capturing','processing','interrupted','failed','readyForReview','completed','deleting')),
                        active_result_revision_id TEXT
                    );
                    CREATE INDEX jobs_created_at_idx ON jobs(created_at DESC);
                    CREATE TABLE attempts (
                        id TEXT PRIMARY KEY NOT NULL,
                        job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
                        pipeline TEXT NOT NULL CHECK(pipeline IN ('live','finalize','reprocess')),
                        state TEXT NOT NULL CHECK(state IN ('queued','running','interrupted','failed','succeeded','cancelled')),
                        config_snapshot BLOB NOT NULL,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL,
                        checkpoint_stage TEXT,
                        checkpoint_offset INTEGER NOT NULL CHECK(checkpoint_offset >= 0),
                        failure_message TEXT
                    );
                    CREATE INDEX attempts_job_idx ON attempts(job_id, created_at);
                    PRAGMA user_version = 1;
                    COMMIT;
                    """, operation: "migrate jobs v1")
                version = 1
            }

            if version == 1 {
                try execute("""
                    BEGIN IMMEDIATE;
                    CREATE TABLE result_revisions (
                        id TEXT PRIMARY KEY NOT NULL,
                        job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,
                        attempt_id TEXT NOT NULL REFERENCES attempts(id) ON DELETE CASCADE,
                        version INTEGER NOT NULL CHECK(version > 0),
                        transcript TEXT NOT NULL,
                        created_at REAL NOT NULL,
                        is_active INTEGER NOT NULL DEFAULT 0 CHECK(is_active IN (0,1)),
                        UNIQUE(job_id, version)
                    );
                    CREATE UNIQUE INDEX one_active_revision_per_job_idx
                        ON result_revisions(job_id) WHERE is_active = 1;
                    PRAGMA user_version = 2;
                    COMMIT;
                    """, operation: "migrate jobs v2")
                version = 2
            }

            if version == 2 {
                try execute("""
                    BEGIN IMMEDIATE;
                    CREATE TABLE completed_imports (
                        name TEXT PRIMARY KEY NOT NULL,
                        completed_at REAL NOT NULL,
                        record_count INTEGER NOT NULL CHECK(record_count >= 0)
                    );
                    PRAGMA user_version = 3;
                    COMMIT;
                    """, operation: "migrate jobs v3")
                version = 3
            }

            if version == 3 {
                try execute("""
                    BEGIN IMMEDIATE;
                    CREATE TRIGGER jobs_deletion_is_terminal
                    BEFORE UPDATE OF state ON jobs
                    WHEN OLD.state = 'deleting' AND NEW.state != 'deleting'
                    BEGIN
                        SELECT RAISE(ABORT, 'job deletion in progress');
                    END;
                    CREATE TRIGGER attempts_reject_deleting_jobs
                    BEFORE INSERT ON attempts
                    WHEN (SELECT state FROM jobs WHERE id = NEW.job_id) = 'deleting'
                    BEGIN
                        SELECT RAISE(ABORT, 'job deletion in progress');
                    END;
                    CREATE TRIGGER results_reject_deleting_jobs
                    BEFORE INSERT ON result_revisions
                    WHEN (SELECT state FROM jobs WHERE id = NEW.job_id) = 'deleting'
                    BEGIN
                        SELECT RAISE(ABORT, 'job deletion in progress');
                    END;
                    PRAGMA user_version = 4;
                    COMMIT;
                    """, operation: "migrate jobs v4")
                version = 4
            }

            if version == 4 {
                try execute("""
                    BEGIN IMMEDIATE;
                    ALTER TABLE attempts ADD COLUMN asr_transcript TEXT;
                    ALTER TABLE attempts ADD COLUMN recognized_language_code TEXT;
                    PRAGMA user_version = 5;
                    COMMIT;
                    """, operation: "migrate jobs v5")
                version = 5
            }

            if version == 5 {
                try execute("PRAGMA secure_delete = ON", operation: "enable secure deletion for prompt context migration")
                try removePersistedPromptContexts()
                try execute("VACUUM", operation: "compact sanitized prompt context database")
                try checkpointSanitizedPromptContext()
                try execute("PRAGMA user_version = 6", operation: "set jobs schema version 6")
                version = 6
            }

            if version == 6 {
                try execute("""
                    BEGIN IMMEDIATE;
                    CREATE INDEX IF NOT EXISTS jobs_state_created_at_idx
                        ON jobs(state, created_at DESC, id);
                    PRAGMA user_version = 7;
                    COMMIT;
                    """, operation: "migrate jobs v7")
                version = 7
            }

            if version == 7 {
                try execute("PRAGMA secure_delete = ON", operation: "enable secure deletion for delivery status migration")
                try execute("""
                    BEGIN IMMEDIATE;
                    ALTER TABLE result_revisions ADD COLUMN delivery_status TEXT NOT NULL DEFAULT 'unknown'
                        CHECK(delivery_status IN ('unknown','pending','notRequested','inserted','copiedToClipboard','failed'));
                    ALTER TABLE result_revisions ADD COLUMN delivery_failure_detail TEXT;
                    PRAGMA user_version = 8;
                    COMMIT;
                    """, operation: "migrate jobs v8")
                version = 8
            }
        }
    }

    private func removePersistedPromptContexts() throws {
        try execute("BEGIN IMMEDIATE", operation: "begin prompt context migration")
        do {
            let query = try prepare("SELECT id, config_snapshot FROM attempts")
            defer { sqlite3_finalize(query) }
            var snapshots: [(String, Data)] = []
            while true {
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW,
                      let id = text(query, column: 0),
                      let data = blob(query, column: 1) else {
                    throw JobPersistenceError.invalidData("Ein gespeicherter Diktatversuch enthält keinen gültigen Konfigurations-Snapshot.")
                }
                guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw JobPersistenceError.invalidData("Ein gespeicherter Diktatversuch enthält kein gültiges JSON-Objekt.")
                }
                object.removeValue(forKey: "aiPromptContext")
                object.removeValue(forKey: "livePromptContext")
                object.removeValue(forKey: "finalPromptContext")
                let sanitized = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                snapshots.append((id, sanitized))
            }

            let update = try prepare("UPDATE attempts SET config_snapshot = ? WHERE id = ?")
            defer { sqlite3_finalize(update) }
            for (id, snapshot) in snapshots {
                sqlite3_reset(update)
                sqlite3_clear_bindings(update)
                try bind(snapshot, at: 1, to: update)
                try bind(id, at: 2, to: update, operation: "bind prompt context migration attempt id")
                try stepDone(update, operation: "remove persisted prompt context")
            }
            try execute("COMMIT", operation: "commit prompt context migration")
        } catch let operationError {
            do {
                try execute("ROLLBACK", operation: "rollback prompt context migration")
            } catch let rollbackError {
                throw JobPersistenceError.transactionRollbackFailed(
                    originalError: String(describing: operationError),
                    rollbackError: String(describing: rollbackError))
            }
            throw operationError
        }
    }

    private func checkpointSanitizedPromptContext() throws {
        var logFrames: Int32 = -1
        var checkpointedFrames: Int32 = -1
        let result = sqlite3_wal_checkpoint_v2(
            database,
            nil,
            SQLITE_CHECKPOINT_TRUNCATE,
            &logFrames,
            &checkpointedFrames)
        guard result == SQLITE_OK, logFrames == 0, checkpointedFrames == 0 else {
            throw JobPersistenceError.database(
                code: result == SQLITE_OK ? SQLITE_BUSY : result,
                message: String(cString: sqlite3_errmsg(database)),
                operation: "verify sanitized prompt context checkpoint")
        }
    }

    private func verifyDatabaseIntegrity() throws {
        let statement = try prepare("PRAGMA integrity_check")
        defer { sqlite3_finalize(statement) }

        var failures: [String] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw databaseError("verify database integrity") }
            guard let value = sqlite3_column_text(statement, 0) else {
                failures.append("integrity_check returned an empty result")
                continue
            }
            let message = String(cString: value)
            if message != "ok", failures.count < 8 { failures.append(message) }
        }

        guard failures.isEmpty else {
            throw JobPersistenceError.invalidData(
                "SQLite database integrity check failed: \(failures.prefix(8).joined(separator: "; "))")
        }
    }

    private func verifyForeignKeyIntegrity() throws {
        let statement = try prepare("PRAGMA foreign_key_check")
        defer { sqlite3_finalize(statement) }

        var violations: [String] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw databaseError("verify foreign key integrity") }

            let table = sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "unknown table"
            let row = sqlite3_column_type(statement, 1) == SQLITE_NULL
                ? "without rowid"
                : String(sqlite3_column_int64(statement, 1))
            let parent = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? "unknown parent"
            let constraint = sqlite3_column_int(statement, 3)
            if violations.count < 8 {
                violations.append("\(table) row \(row) references missing \(parent) (constraint \(constraint))")
            }
        }

        guard violations.isEmpty else {
            throw JobPersistenceError.invalidData(
                "SQLite foreign key check failed: \(violations.prefix(8).joined(separator: "; "))")
        }
    }

    private func schemaMigrationBackupDirectory() -> URL {
        databaseURL.deletingLastPathComponent()
            .appendingPathComponent("sqlite-schema-backups", isDirectory: true)
    }

    private func sanitizeExistingSchemaMigrationBackups() throws {
        let fileManager = FileManager.default
        let directory = schemaMigrationBackupDirectory()
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let contents = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for url in contents where isPendingSchemaMigrationBackupComponent(url.lastPathComponent) {
            try fileManager.removeItem(at: url)
        }
        let backups = contents
            .filter { isSchemaMigrationBackupComponent($0.lastPathComponent) && $0.pathExtension == "sqlite" }
        for backup in backups {
            do {
                try SQLiteDatabaseSnapshot.removePersistedPromptContexts(from: backup)
            } catch let sanitationError {
                do {
                    try removeSchemaMigrationBackupArtifacts(at: backup)
                } catch let cleanupError {
                    throw JobPersistenceError.invalidData(
                        "Schema-Migrationssicherung \(backup.lastPathComponent) konnte nicht bereinigt (\(sanitationError.localizedDescription)) oder entfernt (\(cleanupError.localizedDescription)) werden.")
                }
            }
        }
    }

    private func removeSchemaMigrationBackupArtifacts(at backupURL: URL) throws {
        let fileManager = FileManager.default
        for path in [backupURL.path, backupURL.path + "-wal", backupURL.path + "-shm", backupURL.path + "-journal"] {
            guard fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(atPath: path)
        }
    }

    private func removeSchemaMigrationBackupSidecars(at backupURL: URL) throws {
        let fileManager = FileManager.default
        for path in [backupURL.path + "-wal", backupURL.path + "-shm", backupURL.path + "-journal"] {
            guard fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(atPath: path)
        }
    }

    private func removeSchemaMigrationBackups() throws {
        let fileManager = FileManager.default
        let directory = schemaMigrationBackupDirectory()
        guard fileManager.fileExists(atPath: directory.path) else { return }
        for url in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            guard isSchemaMigrationBackupComponent(url.lastPathComponent)
                || isPendingSchemaMigrationBackupComponent(url.lastPathComponent) else { continue }
            try fileManager.removeItem(at: url)
        }
    }

    private func isSchemaMigrationBackupComponent(_ name: String) -> Bool {
        isVersionedSchemaMigrationBackupComponent(name, suffix: ".sqlite")
    }

    private func isPendingSchemaMigrationBackupComponent(_ name: String) -> Bool {
        isVersionedSchemaMigrationBackupComponent(name, suffix: ".sqlite.pending")
    }

    private func isVersionedSchemaMigrationBackupComponent(_ name: String, suffix: String) -> Bool {
        let base: String
        if name.hasSuffix("-wal") || name.hasSuffix("-shm") {
            base = String(name.dropLast(4))
        } else if name.hasSuffix("-journal") {
            base = String(name.dropLast(8))
        } else {
            base = name
        }
        guard base.hasPrefix("schema-v"), base.hasSuffix(suffix) else { return false }
        let stem = base.dropLast(suffix.count)
        let versionStart = stem.index(stem.startIndex, offsetBy: "schema-v".count)
        guard let separator = stem[versionStart...].firstIndex(of: "-") else { return false }
        return Int(stem[versionStart..<separator]) != nil
            && UUID(uuidString: String(stem[stem.index(after: separator)...])) != nil
    }

    private func legacyHistoryImportExists() throws -> Bool {
        let statement = try prepare("SELECT 1 FROM completed_imports WHERE name = ?")
        defer { sqlite3_finalize(statement) }
        try bind("macos-transcript-history-v1", at: 1, to: statement, operation: "check legacy import")
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw databaseError("check legacy import") }
        return result == SQLITE_ROW
    }

    private func validatePreviouslyImportedLegacyTranscript(_ record: LegacyTranscriptRecord) throws {
        let transcript = record.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { return }
        let statement = try prepare("""
            SELECT result_revisions.transcript, result_revisions.created_at,
                   attempts.pipeline, attempts.config_snapshot
            FROM jobs
            JOIN result_revisions ON result_revisions.job_id = jobs.id
            JOIN attempts ON attempts.id = result_revisions.attempt_id
            WHERE jobs.id = ? AND jobs.state != 'deleting'
            """)
        defer { sqlite3_finalize(statement) }
        try bind(record.id.uuidString, at: 1, to: statement, operation: "verify legacy transcript id")
        let expectedPipeline = record.mode == "streaming" ? DictationPipeline.live : .finalize
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw databaseError("verify legacy transcript") }
            guard text(statement, column: 0) == transcript,
                  abs(sqlite3_column_double(statement, 1) - record.createdAt.timeIntervalSince1970) < 5,
                  text(statement, column: 2) == expectedPipeline.rawValue,
                  let snapshotData = blob(statement, column: 3)
            else { continue }
            let snapshot = try JSONDecoder().decode(DictationConfigurationSnapshot.self, from: snapshotData)
            if snapshot.languageCode == record.languageCode { return }
        }
        throw JobPersistenceError.invalidData(
            "Der alte Verlauf enthält einen neuen oder abweichenden Eintrag (\(record.id.uuidString)). Die Quelldatei bleibt erhalten; ein Abgleich ist erforderlich.")
    }

    private func insertLegacyTranscript(_ record: LegacyTranscriptRecord) throws -> Bool {
        let transcript = record.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { return false }
        let existingJob = try prepare("""
            SELECT result_revisions.transcript, result_revisions.created_at,
                   attempts.pipeline, attempts.config_snapshot
            FROM jobs
            LEFT JOIN result_revisions
                ON result_revisions.id = jobs.active_result_revision_id
            LEFT JOIN attempts ON attempts.id = result_revisions.attempt_id
            WHERE jobs.id = ?
            """)
        defer { sqlite3_finalize(existingJob) }
        try bind(record.id.uuidString, at: 1, to: existingJob, operation: "check existing legacy job")
        let existingResult = sqlite3_step(existingJob)
        if existingResult == SQLITE_ROW {
            let existingCreatedAt: Date?
            if sqlite3_column_type(existingJob, 1) == SQLITE_NULL {
                existingCreatedAt = nil
            } else {
                existingCreatedAt = Date(timeIntervalSince1970: sqlite3_column_double(existingJob, 1))
            }
            guard let existingTranscript = text(existingJob, column: 0),
                  let pipeline = text(existingJob, column: 2),
                  let snapshotData = blob(existingJob, column: 3),
                  let existingCreatedAt else {
                throw JobPersistenceError.idempotencyConflict(entity: "legacy transcript", id: record.id)
            }
            let snapshot = try JSONDecoder().decode(DictationConfigurationSnapshot.self, from: snapshotData)
            let expectedPipeline = record.mode == "streaming" ? DictationPipeline.live : .finalize
            let timestampsMatch = abs(existingCreatedAt.timeIntervalSince(record.createdAt)) < 5
            guard existingTranscript == transcript,
                  snapshot.languageCode == record.languageCode,
                  pipeline == expectedPipeline.rawValue,
                  timestampsMatch else {
                throw JobPersistenceError.idempotencyConflict(entity: "legacy transcript", id: record.id)
            }
            return false
        }
        guard existingResult == SQLITE_DONE else {
            throw databaseError("check existing legacy job")
        }
        let attemptID = UUID()
        let job = DictationJob(
            id: record.id,
            createdAt: record.createdAt,
            updatedAt: record.createdAt,
            state: .completed,
            activeResultRevisionID: nil
        )
        let attempt = DictationProcessingAttempt(
            id: attemptID,
            jobID: record.id,
            pipeline: record.mode == "streaming" ? .live : .finalize,
            state: .succeeded,
            configuration: .legacyHistoryImport(languageCode: record.languageCode),
            createdAt: record.createdAt,
            updatedAt: record.createdAt,
            checkpointStage: DictationProcessingCheckpointStage.legacyHistoryImport.rawValue,
            checkpointOffset: 0,
            failureMessage: nil
        )
        try insertJob(job)
        try insertAttempt(attempt)

        let revisionID = UUID()
        let result = try prepare("INSERT INTO result_revisions(id, job_id, attempt_id, version, transcript, created_at, is_active) VALUES (?, ?, ?, 1, ?, ?, 1)")
        defer { sqlite3_finalize(result) }
        try bind(revisionID.uuidString, at: 1, to: result, operation: "insert legacy result id")
        try bind(record.id.uuidString, at: 2, to: result, operation: "insert legacy job id")
        try bind(attemptID.uuidString, at: 3, to: result, operation: "insert legacy attempt id")
        try bind(transcript, at: 4, to: result, operation: "insert legacy transcript")
        sqlite3_bind_double(result, 5, record.createdAt.timeIntervalSince1970)
        try stepDone(result, operation: "insert legacy result")

        let update = try prepare("UPDATE jobs SET active_result_revision_id = ? WHERE id = ?")
        defer { sqlite3_finalize(update) }
        try bind(revisionID.uuidString, at: 1, to: update, operation: "set legacy active result")
        try bind(record.id.uuidString, at: 2, to: update, operation: "find legacy job")
        try stepDone(update, operation: "set legacy active result")
        return true
    }

    private func decodeJob(_ statement: OpaquePointer) throws -> DictationJob {
        guard let id = uuid(statement, column: 0), let stateValue = text(statement, column: 3),
              let state = DictationJobState(rawValue: stateValue) else {
            throw JobPersistenceError.invalidData("Malformed job row.")
        }
        return DictationJob(
            id: id,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
            state: state,
            activeResultRevisionID: text(statement, column: 4).flatMap(UUID.init(uuidString:))
        )
    }

    private func readJob(id: UUID) throws -> DictationJob {
        let statement = try prepare("SELECT id, created_at, updated_at, state, active_result_revision_id FROM jobs WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        try bind(id.uuidString, at: 1, to: statement, operation: "verify idempotent job")
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw JobPersistenceError.notFound(entity: "job", id: id)
        }
        return try decodeJob(statement)
    }

    private func decodeAttempt(_ statement: OpaquePointer) throws -> DictationProcessingAttempt {
        guard let id = uuid(statement, column: 0), let jobID = uuid(statement, column: 1),
              let pipelineValue = text(statement, column: 2), let pipeline = DictationPipeline(rawValue: pipelineValue),
              let stateValue = text(statement, column: 3), let state = ProcessingAttemptState(rawValue: stateValue),
              let snapshotData = blob(statement, column: 4) else {
            throw JobPersistenceError.invalidData("Malformed processing attempt row.")
        }
        let snapshot = try JSONDecoder().decode(DictationConfigurationSnapshot.self, from: snapshotData)
        var attempt = DictationProcessingAttempt(
            id: id, jobID: jobID, pipeline: pipeline, state: state, configuration: snapshot,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
            checkpointStage: text(statement, column: 7),
            checkpointOffset: sqlite3_column_int64(statement, 8),
            failureMessage: text(statement, column: 9)
        )
        attempt.asrTranscript = text(statement, column: 10)
        attempt.recognizedLanguageCode = text(statement, column: 11)
        return attempt
    }

    private func readAttempt(id: UUID) throws -> DictationProcessingAttempt {
        let statement = try prepare("SELECT id, job_id, pipeline, state, config_snapshot, created_at, updated_at, checkpoint_stage, checkpoint_offset, failure_message, asr_transcript, recognized_language_code FROM attempts WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        try bind(id.uuidString, at: 1, to: statement, operation: "verify idempotent attempt")
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw JobPersistenceError.notFound(entity: "attempt", id: id)
        }
        return try decodeAttempt(statement)
    }

    private func insertJob(_ job: DictationJob) throws {
        let statement = try prepare(
            "INSERT INTO jobs(id, created_at, updated_at, state, active_result_revision_id) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING"
        )
        defer { sqlite3_finalize(statement) }
        try bind(job.id.uuidString, at: 1, to: statement, operation: "insert job id")
        sqlite3_bind_double(statement, 2, job.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, job.updatedAt.timeIntervalSince1970)
        try bind(job.state.rawValue, at: 4, to: statement, operation: "insert job state")
        bind(job.activeResultRevisionID?.uuidString, at: 5, to: statement)
        try stepDone(statement, operation: "insert job")
        if sqlite3_changes(database) == 0, try readJob(id: job.id) != job {
            throw JobPersistenceError.idempotencyConflict(entity: "job", id: job.id)
        }
    }

    private func insertAttempt(_ attempt: DictationProcessingAttempt) throws {
        let snapshot = try JSONEncoder().encode(attempt.configuration)
        let statement = try prepare("INSERT INTO attempts(id, job_id, pipeline, state, config_snapshot, created_at, updated_at, checkpoint_stage, checkpoint_offset, failure_message, asr_transcript, recognized_language_code) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING")
        defer { sqlite3_finalize(statement) }
        try bind(attempt.id.uuidString, at: 1, to: statement, operation: "insert attempt id")
        try bind(attempt.jobID.uuidString, at: 2, to: statement, operation: "insert attempt job id")
        try bind(attempt.pipeline.rawValue, at: 3, to: statement, operation: "insert attempt pipeline")
        try bind(attempt.state.rawValue, at: 4, to: statement, operation: "insert attempt state")
        try bind(snapshot, at: 5, to: statement)
        sqlite3_bind_double(statement, 6, attempt.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 7, attempt.updatedAt.timeIntervalSince1970)
        bind(attempt.checkpointStage, at: 8, to: statement)
        sqlite3_bind_int64(statement, 9, attempt.checkpointOffset)
        bind(attempt.failureMessage, at: 10, to: statement)
        bind(attempt.asrTranscript, at: 11, to: statement)
        bind(attempt.recognizedLanguageCode, at: 12, to: statement)
        try stepDone(statement, operation: "insert attempt")
        if sqlite3_changes(database) == 0, try readAttempt(id: attempt.id) != attempt {
            throw JobPersistenceError.idempotencyConflict(entity: "attempt", id: attempt.id)
        }
    }

    private func withLock<Value>(_ operation: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw databaseError("prepare SQL") }
        return statement
    }

    private func execute(_ sql: String, operation: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &message)
        guard result == SQLITE_OK else {
            let detail = message.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            sqlite3_free(message)
            throw JobPersistenceError.database(code: result, message: detail, operation: operation)
        }
    }

    private func stepDone(_ statement: OpaquePointer, operation: String) throws {
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE else {
            throw JobPersistenceError.database(
                code: result, message: String(cString: sqlite3_errmsg(database)), operation: operation
            )
        }
    }

    private func databaseError(_ operation: String) -> JobPersistenceError {
        JobPersistenceError.database(
            code: sqlite3_errcode(database), message: String(cString: sqlite3_errmsg(database)), operation: operation
        )
    }

    private func bind(_ value: String, at index: Int32, to statement: OpaquePointer, operation: String) throws {
        let result = sqlite3_bind_text(statement, index, value, -1, transient)
        guard result == SQLITE_OK else { throw databaseError(operation) }
    }

    private func bind(_ value: String?, at index: Int32, to statement: OpaquePointer) {
        guard let value else { sqlite3_bind_null(statement, index); return }
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    private func bind(_ value: Data, at index: Int32, to statement: OpaquePointer) throws {
        let result = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), transient)
        }
        guard result == SQLITE_OK else { throw databaseError("bind snapshot") }
    }

    private func text(_ statement: OpaquePointer, column: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: value)
    }

    private func blob(_ statement: OpaquePointer, column: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private func uuid(_ statement: OpaquePointer, column: Int32) -> UUID? {
        text(statement, column: column).flatMap(UUID.init(uuidString:))
    }

    private var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}

private enum SQLiteDatabaseSnapshot {
    static func copy(source: OpaquePointer, to destinationURL: URL) throws {
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw JobPersistenceError.invalidData(
                "Backup destination already exists: \(destinationURL.lastPathComponent).")
        }
        try SecurePersistence.ensureParentDirectory(for: destinationURL)

        var destination: OpaquePointer?
        let openResult = sqlite3_open_v2(
            destinationURL.path,
            &destination,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil)
        guard openResult == SQLITE_OK, let destination else {
            let message = destination.map { String(cString: sqlite3_errmsg($0)) } ?? "No destination database handle"
            if let destination { sqlite3_close(destination) }
            throw JobPersistenceError.database(
                code: openResult, message: message, operation: "create database snapshot")
        }
        defer { sqlite3_close(destination) }
        sqlite3_busy_timeout(destination, 5_000)

        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else {
            throw JobPersistenceError.database(
                code: sqlite3_errcode(destination),
                message: String(cString: sqlite3_errmsg(destination)),
                operation: "initialize database snapshot")
        }
        var stepResult: Int32 = SQLITE_OK
        var contentionRetries = 0
        while true {
            stepResult = sqlite3_backup_step(backup, 128)
            if stepResult == SQLITE_OK { continue }
            guard stepResult == SQLITE_BUSY || stepResult == SQLITE_LOCKED else { break }
            contentionRetries += 1
            guard contentionRetries <= 50 else { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let finishResult = sqlite3_backup_finish(backup)
        guard stepResult == SQLITE_DONE, finishResult == SQLITE_OK else {
            throw JobPersistenceError.database(
                code: stepResult == SQLITE_DONE ? finishResult : stepResult,
                message: String(cString: sqlite3_errmsg(destination)),
                operation: "copy database snapshot")
        }
        try finalizeStandaloneBackup(destination, at: destinationURL, operationPrefix: "snapshot")
    }

    static func removePersistedPromptContexts(from url: URL) throws {
        var handle: OpaquePointer?
        let openResult = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil)
        guard openResult == SQLITE_OK, let database = handle else {
            if let handle { sqlite3_close(handle) }
            throw JobPersistenceError.database(
                code: openResult,
                message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite backup could not be opened.",
                operation: "open schema backup for prompt context cleanup")
        }
        defer { sqlite3_close(database) }
        try execute("PRAGMA secure_delete = ON", on: database, operation: "enable secure deletion in schema backup")
        try execute("BEGIN IMMEDIATE", on: database, operation: "begin schema backup prompt context cleanup")
        do {
            var query: OpaquePointer?
            let queryResult = sqlite3_prepare_v2(database, "SELECT id, config_snapshot FROM attempts", -1, &query, nil)
            guard queryResult == SQLITE_OK, let query else {
                throw databaseError(database, code: queryResult, operation: "prepare schema backup prompt context cleanup")
            }
            defer { sqlite3_finalize(query) }
            var snapshots: [(String, Data)] = []
            while true {
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW,
                      let rawID = sqlite3_column_text(query, 0),
                      let rawData = sqlite3_column_blob(query, 1) else {
                    throw JobPersistenceError.invalidData("Schema backup contains an invalid attempt snapshot.")
                }
                let id = String(cString: rawID)
                let data = Data(bytes: rawData, count: Int(sqlite3_column_bytes(query, 1)))
                guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw JobPersistenceError.invalidData("Schema backup contains an invalid attempt snapshot object.")
                }
                let containsPromptContext = object["aiPromptContext"] != nil
                    || object["livePromptContext"] != nil
                    || object["finalPromptContext"] != nil
                object.removeValue(forKey: "aiPromptContext")
                object.removeValue(forKey: "livePromptContext")
                object.removeValue(forKey: "finalPromptContext")
                if containsPromptContext {
                    snapshots.append((id, try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])))
                }
            }

            guard !snapshots.isEmpty else {
                try execute("COMMIT", on: database, operation: "commit unchanged schema backup cleanup")
                try finalizeStandaloneBackup(database, at: url, operationPrefix: "unchanged schema backup")
                return
            }

            var update: OpaquePointer?
            let updateResult = sqlite3_prepare_v2(
                database,
                "UPDATE attempts SET config_snapshot = ? WHERE id = ?",
                -1,
                &update,
                nil)
            guard updateResult == SQLITE_OK, let update else {
                throw databaseError(database, code: updateResult, operation: "prepare schema backup prompt context update")
            }
            defer { sqlite3_finalize(update) }
            for (id, snapshot) in snapshots {
                sqlite3_reset(update)
                sqlite3_clear_bindings(update)
                let bindSnapshotResult = snapshot.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(update, 1, bytes.baseAddress, Int32(bytes.count), transient)
                }
                guard bindSnapshotResult == SQLITE_OK else {
                    throw databaseError(database, code: bindSnapshotResult, operation: "bind schema backup snapshot")
                }
                let bindIDResult = sqlite3_bind_text(update, 2, id, -1, transient)
                guard bindIDResult == SQLITE_OK else {
                    throw databaseError(database, code: bindIDResult, operation: "bind schema backup attempt id")
                }
                let stepResult = sqlite3_step(update)
                guard stepResult == SQLITE_DONE else {
                    throw databaseError(database, code: stepResult, operation: "remove prompt context from schema backup")
                }
            }
            try execute("COMMIT", on: database, operation: "commit schema backup prompt context cleanup")
        } catch let operationError {
            do { try execute("ROLLBACK", on: database, operation: "rollback schema backup prompt context cleanup") }
            catch let rollbackError {
                throw JobPersistenceError.transactionRollbackFailed(
                    originalError: String(describing: operationError),
                    rollbackError: String(describing: rollbackError))
            }
            throw operationError
        }
        try execute("VACUUM", on: database, operation: "compact sanitized schema backup")
        try finalizeStandaloneBackup(database, at: url, operationPrefix: "sanitized schema backup")
    }

    private static func finalizeStandaloneBackup(
        _ database: OpaquePointer,
        at url: URL,
        operationPrefix: String
    ) throws {
        var logFrames: Int32 = -1
        var checkpointedFrames: Int32 = -1
        let checkpointResult = sqlite3_wal_checkpoint_v2(
            database, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames)
        guard checkpointResult == SQLITE_OK else {
            throw JobPersistenceError.database(
                code: checkpointResult,
                message: String(cString: sqlite3_errmsg(database)),
                operation: "\(operationPrefix) checkpoint WAL")
        }

        var journalStatement: OpaquePointer?
        let journalResult = sqlite3_prepare_v2(
            database, "PRAGMA journal_mode = DELETE", -1, &journalStatement, nil)
        guard journalResult == SQLITE_OK, let journalStatement else {
            throw JobPersistenceError.database(
                code: journalResult,
                message: String(cString: sqlite3_errmsg(database)),
                operation: "\(operationPrefix) journal mode")
        }
        let journalStep = sqlite3_step(journalStatement)
        let journalMode = sqlite3_column_text(journalStatement, 0).map { String(cString: $0) }
        sqlite3_finalize(journalStatement)
        guard journalStep == SQLITE_ROW, journalMode?.lowercased() == "delete" else {
            throw JobPersistenceError.invalidData(
                "SQLite-Sicherung konnte nicht als eigenständige Datei abgeschlossen werden.")
        }
        try verify(database)
        try SecurePersistence.hardenFileIfPresent(at: url)
    }

    private static func execute(_ sql: String, on database: OpaquePointer, operation: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            sqlite3_free(errorMessage)
            throw JobPersistenceError.database(code: result, message: message, operation: operation)
        }
    }

    private static func databaseError(
        _ database: OpaquePointer,
        code: Int32,
        operation: String
    ) -> JobPersistenceError {
        JobPersistenceError.database(
            code: code,
            message: String(cString: sqlite3_errmsg(database)),
            operation: operation)
    }

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    static func verify(_ database: OpaquePointer) throws {
        var integrityStatement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(database, "PRAGMA integrity_check", -1, &integrityStatement, nil)
        guard prepareResult == SQLITE_OK, let integrityStatement else {
            throw JobPersistenceError.database(
                code: prepareResult,
                message: String(cString: sqlite3_errmsg(database)),
                operation: "prepare database integrity check")
        }
        defer { sqlite3_finalize(integrityStatement) }
        guard sqlite3_step(integrityStatement) == SQLITE_ROW,
              let result = sqlite3_column_text(integrityStatement, 0),
              String(cString: result) == "ok"
        else {
            throw JobPersistenceError.invalidData("Database snapshot failed SQLite integrity_check.")
        }

        var versionStatement: OpaquePointer?
        let versionPrepareResult = sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &versionStatement, nil)
        guard versionPrepareResult == SQLITE_OK, let versionStatement else {
            throw JobPersistenceError.database(
                code: versionPrepareResult,
                message: String(cString: sqlite3_errmsg(database)),
                operation: "prepare database version check")
        }
        defer { sqlite3_finalize(versionStatement) }
        guard sqlite3_step(versionStatement) == SQLITE_ROW else {
            throw JobPersistenceError.invalidData("Database snapshot has no schema version.")
        }
        let version = Int(sqlite3_column_int(versionStatement, 0))
        guard version > 0, version <= 8 else {
            throw JobPersistenceError.invalidData("Database snapshot has unsupported schema version \(version).")
        }
    }
}
