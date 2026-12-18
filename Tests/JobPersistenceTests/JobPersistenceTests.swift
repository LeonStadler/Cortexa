import Foundation
import SQLite3
import XCTest
@testable import JobPersistence

final class JobPersistenceTests: XCTestCase {
    func testAppendingRejectsInconsistentActiveResultReference() throws {
        for invalidPointer in ["missing", "inactive", "foreign"] {
            let url = try temporaryDatabaseURL()
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            let job = makeJob()
            let attempt = makeAttempt(jobID: job.id)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
            let original = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: "original", createdAt: Date())
            let other = makeJob()
            let otherAttempt = makeAttempt(jobID: other.id)
            try repository.createJobAndAttempt(job: other, attempt: otherAttempt)
            let foreign = try repository.appendResultRevision(jobID: other.id, attemptID: otherAttempt.id,
                transcript: "other", createdAt: Date())
            var database: OpaquePointer?
            XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
            let handle = try XCTUnwrap(database)
            defer { sqlite3_close(handle) }
            let pointer = invalidPointer == "missing" ? "NULL" : "'\(invalidPointer == "foreign" ? foreign.id.uuidString : original.id.uuidString)'"
            XCTAssertEqual(sqlite3_exec(handle, "UPDATE jobs SET active_result_revision_id = \(pointer) WHERE id = '\(job.id.uuidString)'", nil, nil, nil), SQLITE_OK)
            if invalidPointer == "inactive" {
                XCTAssertEqual(sqlite3_exec(handle, "UPDATE result_revisions SET is_active = 0 WHERE id = '\(original.id.uuidString)'", nil, nil, nil), SQLITE_OK)
            }
            XCTAssertThrowsError(try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: "rejected", createdAt: Date())) { error in
                guard case JobPersistenceError.invalidData = error else {
                    return XCTFail("Expected invalid data, got \(error)")
                }
            }
            XCTAssertEqual(try repository.resultRevisions(jobID: job.id).count, 1)
        }
    }

    func testReprocessingPreservesActiveResultAndOtherAttemptCheckpoints() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let job = makeJob()
        let originalAttempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: originalAttempt)
        let original = try repository.appendResultRevision(jobID: job.id, attemptID: originalAttempt.id,
            transcript: "original", createdAt: Date())
        let interrupted = makeAttempt(jobID: job.id)
        try repository.beginAttempt(interrupted, updatedAt: Date())
        try repository.saveASRCheckpoint(attemptID: interrupted.id, transcript: "recoverable ASR",
            recognizedLanguageCode: "de", updatedAt: Date())
        try repository.transitionJobAndAttempt(jobID: job.id, attemptID: interrupted.id,
            jobState: .interrupted, attemptState: .interrupted, checkpointStage: nil,
            failureMessage: nil, updatedAt: Date())
        let replacementAttempt = makeAttempt(jobID: job.id)
        try repository.beginAttempt(replacementAttempt, updatedAt: Date())
        try repository.saveASRCheckpoint(attemptID: replacementAttempt.id, transcript: "new ASR",
            recognizedLanguageCode: "de", updatedAt: Date())
        let replacement = try repository.appendResultRevision(jobID: job.id, attemptID: replacementAttempt.id,
            transcript: "replacement", createdAt: Date())
        let reopened = try SQLiteDictationJobRepository(databaseURL: url)
        XCTAssertFalse(replacement.isActive)
        XCTAssertEqual(try reopened.job(id: job.id).activeResultRevisionID, original.id)
        XCTAssertEqual(try reopened.resultRevisions(jobID: job.id).first(where: \.isActive)?.id, original.id)
        XCTAssertEqual(try reopened.attempt(id: interrupted.id).asrTranscript, "recoverable ASR")
        XCTAssertEqual(try reopened.attempt(id: interrupted.id).state, .interrupted)
        XCTAssertNil(try reopened.attempt(id: replacementAttempt.id).asrTranscript)
    }

    func testFailedLivePartialResultRemainsFailedAndPreservesCheckpoint() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        try repository.saveASRCheckpoint(attemptID: attempt.id, transcript: "full ASR checkpoint",
            recognizedLanguageCode: "de", updatedAt: Date())
        try repository.transitionJobAndAttempt(jobID: job.id, attemptID: attempt.id,
            jobState: .failed, attemptState: .failed, checkpointStage: nil,
            failureMessage: "finalization failed", updatedAt: Date())
        _ = try repository.appendPendingDeliveryResultRevision(jobID: job.id, attemptID: attempt.id,
            transcript: "stable partial", createdAt: Date())
        let reopened = try SQLiteDictationJobRepository(databaseURL: url)
        XCTAssertEqual(try reopened.job(id: job.id).state, .failed)
        let stored = try reopened.attempt(id: attempt.id)
        XCTAssertEqual(stored.state, .failed)
        XCTAssertEqual(stored.asrTranscript, "full ASR checkpoint")
        XCTAssertEqual(stored.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)
        XCTAssertNil(try reopened.completedAt(jobID: job.id))
    }

    func testBoundTextSourceSurvivesActivationAndJobDeletion() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        let original = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
            transcript: "original", createdAt: Date())
        var processing = makeAttempt(jobID: job.id)
        processing.sourceResultRevisionID = original.id
        try repository.beginAttempt(processing, updatedAt: Date())
        let replacement = try repository.appendResultRevision(jobID: job.id, attemptID: processing.id,
            transcript: "replacement", createdAt: Date())
        try repository.activateResultRevision(jobID: job.id, revisionID: replacement.id)
        let reopened = try SQLiteDictationJobRepository(databaseURL: url)
        XCTAssertEqual(try reopened.attempt(id: processing.id).sourceResultRevisionID, original.id)
        XCTAssertEqual(try reopened.resultRevisions(jobID: job.id).first(where: {
            $0.id == processing.sourceResultRevisionID
        })?.transcript, "original")
        try reopened.beginJobDeletion(id: job.id, updatedAt: Date())
        try reopened.deleteJob(id: job.id)
        XCTAssertThrowsError(try reopened.attempt(id: processing.id))
        XCTAssertTrue(try reopened.resultRevisions(jobID: job.id).isEmpty)
    }

    func testV9MigrationProtectsCompletedAudioWithoutChangingHistory() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        let missing = makeJob()
        let future = makeJob()
        let futureDate = Date().addingTimeInterval(86_400)
        let revisionDate = Date(timeIntervalSince1970: 1_700_000_010)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
            _ = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: "partial", createdAt: revisionDate.addingTimeInterval(-1))
            let final = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: "final", createdAt: revisionDate)
            try repository.activateResultRevision(jobID: job.id, revisionID: final.id)
            try repository.createJobAndAttempt(job: missing, attempt: makeAttempt(jobID: missing.id))
            let futureAttempt = makeAttempt(jobID: future.id)
            try repository.createJobAndAttempt(job: future, attempt: futureAttempt)
            _ = try repository.appendResultRevision(jobID: future.id, attemptID: futureAttempt.id,
                transcript: "future", createdAt: futureDate)
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "ALTER TABLE attempts DROP COLUMN source_result_revision_id; UPDATE jobs SET state = 'completed', first_completed_at = 1700000010; PRAGMA user_version = 9;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        let audio = url.deletingLastPathComponent().appendingPathComponent("\(job.id.uuidString).f32")
        try Data([0, 0, 0, 0]).write(to: audio)
        let before = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        do {
            let migrated = try SQLiteDictationJobRepository(databaseURL: url)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(migrated.completedAt(jobID: job.id)), before)
            XCTAssertEqual(try migrated.historyPage(limit: 10, offset: 0, search: "").first(where: { $0.jobID == job.id })?.createdAt, revisionDate)
        }
        let reopened = try SQLiteDictationJobRepository(databaseURL: url)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(reopened.completedAt(jobID: job.id)), before)
        XCTAssertNil(try reopened.completedAt(jobID: missing.id))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(reopened.completedAt(jobID: future.id)).timeIntervalSince1970,
                                    floor(futureDate.timeIntervalSince1970))
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path))
    }

    func testMigratedHistoryUsesRevisionDateAndJobOrder() throws {
        let url = try temporaryDatabaseURL()
        let older = makeJob()
        let newer = DictationJob(id: UUID(), createdAt: older.createdAt.addingTimeInterval(10),
            updatedAt: older.updatedAt, state: .interrupted, activeResultRevisionID: nil)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            for (job, revisionTime) in [(older, 1_700_000_100.0), (newer, 1_700_000_050.0)] {
                let attempt = makeAttempt(jobID: job.id)
                try repository.createJobAndAttempt(job: job, attempt: attempt)
                _ = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                    transcript: "history", createdAt: Date(timeIntervalSince1970: revisionTime))
            }
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; PRAGMA user_version = 8;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        let migrated = try SQLiteDictationJobRepository(databaseURL: url)
        let entries = try migrated.historyPage(limit: 10, offset: 0, search: "")
        XCTAssertEqual(entries.map(\.jobID), [newer.id, older.id])
        XCTAssertEqual(entries.map(\.createdAt), [Date(timeIntervalSince1970: 1_700_000_050), Date(timeIntervalSince1970: 1_700_000_100)])
    }

    func testSchemaV8RetentionBackfillDoesNotExpirePartialResultsEarly() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
            _ = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: "partial", createdAt: Date(timeIntervalSince1970: 1_700_000_010))
            _ = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: "complete", createdAt: Date(timeIntervalSince1970: 1_700_000_020))
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; PRAGMA user_version = 8;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        // Historical partial results cannot establish completion. The migration
        // starts retention no earlier than the migration itself.
        let beforeMigration = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let migrated = try SQLiteDictationJobRepository(databaseURL: url)
        let completion = try XCTUnwrap(migrated.completedAt(jobID: job.id))
        XCTAssertGreaterThanOrEqual(completion, beforeMigration)
    }

    func testHistorySearchAndPaginationCoverOlderResults() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        for index in 0..<105 {
            let job = makeJob()
            let attempt = makeAttempt(jobID: job.id)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
            let text = index == 0 ? "unique archive phrase Äpfel" : "dictation \(index)"
            _ = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id,
                transcript: text, createdAt: Date(timeIntervalSince1970: Double(index + 1)))
        }
        let first = try repository.historyPage(limit: 50, offset: 0, search: "")
        let second = try repository.historyPage(limit: 50, offset: 50, search: "")
        let last = try repository.historyPage(limit: 50, offset: 100, search: "")
        XCTAssertEqual(first.count, 50)
        XCTAssertEqual(second.count, 50)
        XCTAssertEqual(last.count, 5)
        XCTAssertEqual(Set((first + second + last).map(\.jobID)).count, 105)
        XCTAssertEqual(try repository.historyPage(limit: 50, offset: 0, search: "ARCHIVE").first?.transcript,
                       "unique archive phrase Äpfel")
        XCTAssertEqual(try repository.historyPage(limit: 50, offset: 0, search: "äPFEL").first?.transcript,
                       "unique archive phrase Äpfel")
    }
    func testCheckpointStageValuesRemainStableForPersistedRows() {
        XCTAssertEqual(DictationProcessingCheckpointStage.capture.rawValue, "capture")
        XCTAssertEqual(DictationProcessingCheckpointStage.audio.rawValue, "audio")
        XCTAssertEqual(DictationProcessingCheckpointStage.audioReady.rawValue, "audio-ready")
        XCTAssertEqual(DictationProcessingCheckpointStage.asr.rawValue, "asr")
        XCTAssertEqual(DictationProcessingCheckpointStage.text.rawValue, "text")
        XCTAssertEqual(DictationProcessingCheckpointStage.asrComplete.rawValue, "asr-complete")
        XCTAssertEqual(DictationProcessingCheckpointStage.complete.rawValue, "complete")
        XCTAssertEqual(
            DictationProcessingCheckpointStage.legacyHistoryImport.rawValue,
            "legacy-history-import")
    }

    func testSchemaV7MigrationSetsExistingDeliveryStatusToUnknownAndCreatesBackup() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        let initialRepository = try SQLiteDictationJobRepository(databaseURL: url)
        try initialRepository.createJobAndAttempt(job: job, attempt: attempt)
        _ = try initialRepository.appendResultRevision(
            jobID: job.id, attemptID: attempt.id, transcript: "v7 history", createdAt: Date())
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; ALTER TABLE result_revisions DROP COLUMN delivery_failure_detail; ALTER TABLE result_revisions DROP COLUMN delivery_status; PRAGMA user_version = 7;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        let migratedRepository = try SQLiteDictationJobRepository(databaseURL: url)
        let revision = try XCTUnwrap(migratedRepository.resultRevisions(jobID: job.id).first)
        XCTAssertEqual(revision.deliveryStatus, .unknown)
        XCTAssertNil(revision.deliveryFailureDetail)
        XCTAssertEqual(try migratedRepository.listActiveHistoryResults().first?.deliveryStatus, .unknown)
        let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(backups.count, 1)
    }

    func testFailedSchemaV8MigrationRollsBackAndCanBeRetried() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
            _ = try repository.appendResultRevision(
                jobID: job.id, attemptID: attempt.id, transcript: "keep through failed migration", createdAt: Date())
        }

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let prepareFailedMigration = """
            ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; ALTER TABLE result_revisions DROP COLUMN delivery_failure_detail;
            ALTER TABLE result_revisions DROP COLUMN delivery_status;
            ALTER TABLE result_revisions ADD COLUMN delivery_failure_detail TEXT;
            PRAGMA user_version = 7;
            """
        XCTAssertEqual(sqlite3_exec(database, prepareFailedMigration, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        XCTAssertThrowsError(try SQLiteDictationJobRepository(databaseURL: url))
        XCTAssertEqual(try databaseSchemaVersion(at: url), 7)
        let columnsAfterFailure = try resultRevisionColumnNames(at: url)
        XCTAssertFalse(columnsAfterFailure.contains("delivery_status"))
        XCTAssertTrue(columnsAfterFailure.contains("delivery_failure_detail"))

        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let repairDatabase = try XCTUnwrap(handle)
        XCTAssertEqual(
            sqlite3_exec(repairDatabase, "ALTER TABLE result_revisions DROP COLUMN delivery_failure_detail", nil, nil, nil),
            SQLITE_OK)
        XCTAssertEqual(sqlite3_close(repairDatabase), SQLITE_OK)

        let retriedRepository = try SQLiteDictationJobRepository(databaseURL: url)
        let retriedJob = try retriedRepository.job(id: job.id)
        XCTAssertEqual(retriedJob.id, job.id)
        XCTAssertEqual(retriedJob.state, .completed)
        let revision = try XCTUnwrap(retriedRepository.resultRevisions(jobID: job.id).first)
        XCTAssertEqual(revision.transcript, "keep through failed migration")
        XCTAssertEqual(revision.deliveryStatus, .unknown)
        XCTAssertEqual(retriedJob.activeResultRevisionID, revision.id)
        let retriedAttempt = try retriedRepository.attempt(id: attempt.id)
        XCTAssertEqual(retriedAttempt.id, attempt.id)
        XCTAssertEqual(retriedAttempt.configuration, attempt.configuration)
        XCTAssertEqual(retriedAttempt.checkpointOffset, attempt.checkpointOffset)
        XCTAssertEqual(retriedAttempt.state, .succeeded)
        XCTAssertEqual(try databaseSchemaVersion(at: url), 11)
    }

    func testPendingDeliveryRevisionCanBeFinalizedIdempotentlyButNotConflicting() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        let now = Date()

        let pending = try repository.appendPendingDeliveryResultRevision(
            jobID: job.id, attemptID: attempt.id, transcript: "delivery candidate", createdAt: now)
        XCTAssertEqual(pending.deliveryStatus, .pending)
        XCTAssertNil(pending.deliveryFailureDetail)

        try repository.finalizeDeliveryStatus(
            revisionID: pending.id, status: .failed, failureDetail: "Target disappeared", updatedAt: now)
        try repository.finalizeDeliveryStatus(
            revisionID: pending.id, status: .failed, failureDetail: "Target disappeared", updatedAt: now)
        let finalized = try XCTUnwrap(repository.resultRevisions(jobID: job.id).first)
        XCTAssertEqual(finalized.deliveryStatus, .failed)
        XCTAssertEqual(finalized.deliveryFailureDetail, "Target disappeared")
        let history = try XCTUnwrap(repository.listActiveHistoryResults().first)
        XCTAssertEqual(history.deliveryStatus, .failed)
        XCTAssertEqual(history.deliveryFailureDetail, "Target disappeared")

        XCTAssertThrowsError(try repository.finalizeDeliveryStatus(
            revisionID: pending.id, status: .inserted, failureDetail: nil, updatedAt: now)) { error in
            XCTAssertEqual(error as? JobPersistenceError, .idempotencyConflict(entity: "delivery status", id: pending.id))
        }
        XCTAssertThrowsError(try repository.finalizeDeliveryStatus(
            revisionID: pending.id, status: .pending, failureDetail: nil, updatedAt: now))
    }

    func testPendingDeliveryStatusSurvivesRepositoryReopenAsUncertain() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        let pending = try repository.appendPendingDeliveryResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "possibly delivered transcript",
            createdAt: Date())

        let reopenedRepository = try SQLiteDictationJobRepository(databaseURL: url)
        let reopenedRevision = try XCTUnwrap(reopenedRepository.resultRevisions(jobID: job.id).first)
        let reopenedHistory = try XCTUnwrap(reopenedRepository.listActiveHistoryResults().first)

        XCTAssertEqual(reopenedRevision.id, pending.id)
        XCTAssertEqual(reopenedRevision.deliveryStatus, .pending)
        XCTAssertEqual(reopenedHistory.deliveryStatus, .pending)
        XCTAssertEqual(reopenedHistory.transcript, "possibly delivered transcript")
    }

    func testExistingAppendAndLegacyImportExposeExpectedDeliveryStatuses() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        let appended = try repository.appendResultRevision(
            jobID: job.id, attemptID: attempt.id, transcript: "normal", createdAt: Date())
        XCTAssertEqual(appended.deliveryStatus, .notRequested)

        let importedID = UUID()
        let imported = try repository.importLegacyHistory([LegacyTranscriptRecord(
            id: importedID, createdAt: Date(), transcript: "legacy", languageCode: "de", mode: "dictation")])
        XCTAssertEqual(imported, 1)
        let legacyRevision = try XCTUnwrap(repository.resultRevisions(jobID: importedID).first)
        XCTAssertEqual(legacyRevision.deliveryStatus, .unknown)
        let history = try XCTUnwrap(repository.listActiveHistoryResults().first { $0.jobID == importedID })
        XCTAssertEqual(history.deliveryStatus, .unknown)
        XCTAssertNil(history.deliveryFailureDetail)
    }

    func testSchemaVersionsOneAndTwoUpgradeWithSnapshotsAndVerifiedBackups() throws {
        for version in [1, 2] {
            let url = try temporaryDatabaseURL()
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let job = makeJob()
            let attempt = makeAttempt(jobID: job.id)
            do {
                let repository = try SQLiteDictationJobRepository(databaseURL: url)
                try repository.createJobAndAttempt(job: job, attempt: attempt)
            }
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
            let database = try XCTUnwrap(handle)
            let dropResults = version == 1 ? "DROP TABLE result_revisions;" : ""
            let sql = """
                ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; ALTER TABLE result_revisions DROP COLUMN delivery_failure_detail;
                ALTER TABLE result_revisions DROP COLUMN delivery_status;
                ALTER TABLE attempts DROP COLUMN recognized_language_code;
                ALTER TABLE attempts DROP COLUMN asr_transcript;
                DROP TRIGGER jobs_deletion_is_terminal;
                DROP TRIGGER attempts_reject_deleting_jobs;
                DROP TRIGGER results_reject_deleting_jobs;
                DROP TABLE completed_imports;
                \(dropResults)
                PRAGMA user_version = \(version);
                """
            XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

            do {
                let repository = try SQLiteDictationJobRepository(databaseURL: url)
                XCTAssertEqual(try repository.job(id: job.id), job)
                XCTAssertEqual(try repository.attempt(id: attempt.id), attempt)
            }
            let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
            let backups = try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "sqlite" }
            XCTAssertEqual(backups.count, 1)
            let backup = try XCTUnwrap(backups.first)
            XCTAssertEqual(sqlite3_open_v2(backup.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
            let backupHandle = try XCTUnwrap(handle)
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(backupHandle, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            XCTAssertEqual(sqlite3_column_int(statement, 0), Int32(version))
            sqlite3_finalize(statement)
            XCTAssertEqual(sqlite3_close(backupHandle), SQLITE_OK)
            let reopened = try SQLiteDictationJobRepository(databaseURL: url)
            XCTAssertEqual(try reopened.attempt(id: attempt.id), attempt)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "sqlite" }.count, 1)
            let restoredURL = url.deletingLastPathComponent().appendingPathComponent("restore/restored.sqlite")
            try SQLiteDictationJobRepository.restoreBackup(from: backup, to: restoredURL)
            let restored = try SQLiteDictationJobRepository(databaseURL: restoredURL)
            XCTAssertEqual(try restored.job(id: job.id), job)
            XCTAssertEqual(try restored.attempt(id: attempt.id), attempt)
        }
    }

    func testHistoricalVersionTwoDatabasePreservesSnapshotOnRecoveryAndReopen() throws {
        let databaseURL = try temporaryDatabaseURL()
        let fixtureDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/JobPersistence", isDirectory: true)
        let schemaSQL = try String(
            contentsOf: fixtureDirectory.appendingPathComponent("schema-v2-with-result.sql"),
            encoding: .utf8)
        let historicalSnapshotJSON = try Data(
            contentsOf: fixtureDirectory.appendingPathComponent("snapshot-v1.json"))
        let snapshotHex = historicalSnapshotJSON
            .map { String(format: "%02X", $0) }
            .joined()
        XCTAssertTrue(schemaSQL.contains("__SNAPSHOT_JSON_HEX__"))

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let fixtureSQL = schemaSQL.replacingOccurrences(
            of: "__SNAPSHOT_JSON_HEX__",
            with: snapshotHex)
        XCTAssertEqual(sqlite3_exec(database, fixtureSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        let jobID = try XCTUnwrap(UUID(uuidString: "11111111-1111-4111-8111-111111111111"))
        let attemptID = try XCTUnwrap(UUID(uuidString: "22222222-2222-4222-8222-222222222222"))
        let staleBackupDirectory = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("sqlite-schema-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: staleBackupDirectory, withIntermediateDirectories: true)
        let staleBackupURL = staleBackupDirectory.appendingPathComponent("schema-v2-\(UUID().uuidString).sqlite")
        let interruptedBackupURL = staleBackupURL.appendingPathExtension("pending")
        try FileManager.default.copyItem(at: databaseURL, to: staleBackupURL)
        try FileManager.default.copyItem(at: databaseURL, to: interruptedBackupURL)
        let interruptedWALURL = URL(fileURLWithPath: interruptedBackupURL.path + "-wal")
        try Data("interrupted WAL with historical private context".utf8).write(to: interruptedWALURL)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: interruptedBackupURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: interruptedWALURL.path))
            let migratedSnapshotData = try persistedSnapshotData(databaseURL: databaseURL)
            XCTAssertFalse(migratedSnapshotData.contains(utf8: "Historischer Kontext für Live- und Finaltext"))
            XCTAssertFalse(migratedSnapshotData.contains(utf8: "aiPromptContext"))
            XCTAssertFalse(migratedSnapshotData.contains(utf8: "livePromptContext"))
            XCTAssertFalse(migratedSnapshotData.contains(utf8: "finalPromptContext"))
            try assertPromptContextAbsentFromSQLiteArtifacts(databaseURL: databaseURL)
            let sanitizedBackupSnapshot = try persistedSnapshotData(databaseURL: staleBackupURL)
            XCTAssertFalse(sanitizedBackupSnapshot.contains(utf8: "Historischer Kontext für Live- und Finaltext"))
            XCTAssertFalse(sanitizedBackupSnapshot.contains(utf8: "aiPromptContext"))
            XCTAssertFalse(sanitizedBackupSnapshot.contains(utf8: "livePromptContext"))
            XCTAssertFalse(sanitizedBackupSnapshot.contains(utf8: "finalPromptContext"))
            XCTAssertEqual(try repository.job(id: jobID).state, .completed)
            let attempt = try repository.attempt(id: attemptID)
            let snapshot = attempt.configuration
            XCTAssertEqual(snapshot.snapshotSchemaVersion, 1)
            XCTAssertEqual(snapshot.pipelineVersion, 1)
            XCTAssertEqual(snapshot.modelID, "whisper-small")
            XCTAssertEqual(snapshot.languageCode, "de-AT")
            XCTAssertEqual(snapshot.asrPrompt, "Cortexa, Wien")
            XCTAssertFalse(snapshot.hasCompleteReprocessingOptions)
            XCTAssertEqual(snapshot.asrOptions.effectiveLatencyProfile, "legacy")
            XCTAssertEqual(snapshot.dictionaryTerms, ["Cortexa", "Wien"])
            XCTAssertEqual(snapshot.legacyDictionaryTerms?.map(\.term), ["Cortexa", "Wien"])
            XCTAssertEqual(snapshot.legacyDictionaryTerms?.map(\.category), ["product", "place"])
            XCTAssertEqual(snapshot.legacyDictionaryTerms?.map(\.languageCode), ["de-AT", nil])
            XCTAssertEqual(snapshot.snippetRules.first?.replacement, "Grüß Gott")
            XCTAssertTrue(snapshot.aiOptions.enabled)

            let encodedSnapshot = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(snapshot)) as? [String: Any]
            XCTAssertNil(encodedSnapshot?["audioProcessing"])
            XCTAssertNil(encodedSnapshot?["asrOptions"])
            XCTAssertNil(encodedSnapshot?["aiPromptContext"])
            XCTAssertNil(encodedSnapshot?["livePromptContext"])
            XCTAssertNil(encodedSnapshot?["finalPromptContext"])
            XCTAssertEqual((encodedSnapshot?["dictionaryTerms"] as? [[String: Any]])?.count, 2)

            let results = try repository.listActiveHistoryResults()
            XCTAssertEqual(results.count, 1)
            XCTAssertEqual(results.first?.jobID, jobID)
            XCTAssertEqual(results.first?.transcript, "Historisches Transkript")
            XCTAssertEqual(results.first?.languageCode, "de-AT")
            XCTAssertEqual(results.first?.pipeline, .live)

            try repository.updateAttempt(attempt)
        }

        do {
            let reopened = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            let attempt = try reopened.attempt(id: attemptID)
            XCTAssertEqual(attempt.configuration.legacyDictionaryTerms?.first?.category, "product")
            XCTAssertEqual(try reopened.listActiveHistoryResults().first?.transcript, "Historisches Transkript")
        }

        let backupDirectory = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("sqlite-schema-backups", isDirectory: true)
        let migrationBackups = try FileManager.default.contentsOfDirectory(
            at: backupDirectory, includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(migrationBackups.count, 2)
        for migrationBackup in migrationBackups {
            let sanitizedBackupData = try persistedSnapshotData(databaseURL: migrationBackup)
            XCTAssertFalse(sanitizedBackupData.contains(utf8: "Historischer Kontext für Live- und Finaltext"))
            XCTAssertFalse(sanitizedBackupData.contains(utf8: "aiPromptContext"))
            XCTAssertFalse(sanitizedBackupData.contains(utf8: "livePromptContext"))
            XCTAssertFalse(sanitizedBackupData.contains(utf8: "finalPromptContext"))
            try assertPromptContextAbsentFromSQLiteArtifacts(databaseURL: migrationBackup)
        }
    }

    func testInvalidExistingSchemaBackupDoesNotBlockValidJobDatabase() throws {
        let databaseURL = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
        }

        let backupDirectory = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("sqlite-schema-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let backupURL = backupDirectory.appendingPathComponent("schema-v7-\(UUID().uuidString).sqlite")
        let walURL = URL(fileURLWithPath: backupURL.path + "-wal")
        try Data("corrupt backup with historical private context".utf8).write(to: backupURL)
        try Data("partial WAL".utf8).write(to: walURL)

        let reopened = try SQLiteDictationJobRepository(databaseURL: databaseURL)

        XCTAssertEqual(try reopened.job(id: job.id), job)
        XCTAssertEqual(try reopened.attempt(id: attempt.id), attempt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURL.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: backupDirectory, includingPropertiesForKeys: nil).isEmpty)
    }

    func testSchemaMigrationCreatesVerifiedBackupAndDeletionRemovesIt() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        try createVersionThreeDatabase(at: url, job: job)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        XCTAssertEqual(try repository.job(id: job.id), job)
        let directory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int, 0o600)
        let isolated = url.deletingLastPathComponent().appendingPathComponent("isolated-copy.sqlite")
        try FileManager.default.copyItem(at: backup, to: isolated)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(isolated.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 3)
        sqlite3_finalize(statement)
        statement = nil
        XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM jobs", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 1)
        sqlite3_finalize(statement)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        for suffix in ["-wal", "-shm", "-journal"] {
            try Data("stale".utf8).write(to: URL(fileURLWithPath: backup.path + suffix))
        }
        let unrelated = directory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: unrelated)
        try repository.beginJobDeletion(id: job.id, updatedAt: Date())
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["keep.txt"])
    }

    func testSchemaMigrationStopsIfBackupCannotBeCreated() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try createVersionThreeDatabase(at: url, job: job, attempt: attempt)
        let originalSnapshot = try persistedSnapshotData(databaseURL: url)
        let blockedDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        try Data("occupied".utf8).write(to: blockedDirectory)
        XCTAssertThrowsError(try SQLiteDictationJobRepository(databaseURL: url))
        XCTAssertEqual(try databaseSchemaVersion(at: url), 3)
        XCTAssertEqual(try persistedSnapshotData(databaseURL: url), originalSnapshot)

        try FileManager.default.removeItem(at: blockedDirectory)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        XCTAssertEqual(try repository.job(id: job.id), job)
        XCTAssertEqual(try repository.attempt(id: attempt.id), attempt)
        XCTAssertEqual(try databaseSchemaVersion(at: url), 11)

        let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        let backupArtifacts = try FileManager.default.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: nil)
        XCTAssertEqual(backupArtifacts.filter { $0.pathExtension == "sqlite" }.count, 1)
        XCTAssertFalse(
            backupArtifacts.contains { $0.lastPathComponent.contains(".sqlite.pending") },
            "Unexpected pending backup artifacts: \(backupArtifacts.map(\.lastPathComponent).joined(separator: ", "))")
    }

    func testOpeningDatabaseWithForeignKeyViolationFailsBeforeMutation() throws {
        let url = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let fixtureSQL = """
            PRAGMA foreign_keys = OFF;
            CREATE TABLE jobs (id TEXT PRIMARY KEY NOT NULL);
            CREATE TABLE attempts (
                id TEXT PRIMARY KEY NOT NULL,
                job_id TEXT NOT NULL REFERENCES jobs(id)
            );
            INSERT INTO attempts (id, job_id) VALUES ('attempt-1', 'missing-job');
            PRAGMA user_version = 1;
            """
        XCTAssertEqual(sqlite3_exec(database, fixtureSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        let originalDatabase = try Data(contentsOf: url)

        XCTAssertThrowsError(try SQLiteDictationJobRepository(databaseURL: url)) { error in
            guard case JobPersistenceError.invalidData(let message) = error else {
                return XCTFail("Expected invalid database data error, got: \(error)")
            }
            XCTAssertTrue(message.contains("foreign key check failed"))
            XCTAssertTrue(message.contains("attempts"))
        }

        XCTAssertEqual(try Data(contentsOf: url), originalDatabase)
        let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupDirectory.path))
    }

    func testOpeningDatabaseWithFailedCheckConstraintFailsBeforeMutation() throws {
        let url = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let fixtureSQL = """
            PRAGMA ignore_check_constraints = ON;
            CREATE TABLE jobs (
                id TEXT PRIMARY KEY NOT NULL,
                state TEXT NOT NULL CHECK(state IN ('completed'))
            );
            INSERT INTO jobs (id, state) VALUES ('job-1', 'invalid-state');
            PRAGMA user_version = 1;
            """
        XCTAssertEqual(sqlite3_exec(database, fixtureSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        let originalDatabase = try Data(contentsOf: url)

        XCTAssertThrowsError(try SQLiteDictationJobRepository(databaseURL: url)) { error in
            guard case JobPersistenceError.invalidData(let message) = error else {
                return XCTFail("Expected invalid database data error, got: \(error)")
            }
            XCTAssertTrue(message.contains("integrity check failed"))
            XCTAssertTrue(message.contains("CHECK constraint failed"))
        }

        XCTAssertEqual(try Data(contentsOf: url), originalDatabase)
        let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupDirectory.path))
    }

    func testHistoryProjectionReturnsOnlyActiveResultAndExcludesDeletingJobs() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        _ = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id, transcript: "first", createdAt: Date())
        let latest = try repository.appendResultRevision(jobID: job.id, attemptID: attempt.id, transcript: "second", createdAt: Date(timeIntervalSince1970: 1_700_000_010))

        XCTAssertFalse(latest.isActive)
        XCTAssertEqual(try repository.listActiveHistoryResults().first?.transcript, "first")
        try repository.activateResultRevision(jobID: job.id, revisionID: latest.id)
        let entries = try repository.listActiveHistoryResults()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.jobID, job.id)
        XCTAssertEqual(entries.first?.transcript, "second")
        XCTAssertEqual(try XCTUnwrap(entries.first?.createdAt).timeIntervalSince1970,
                       latest.createdAt.timeIntervalSince1970, accuracy: 0.000_001)
        XCTAssertEqual(entries.first?.languageCode, attempt.configuration.languageCode)
        XCTAssertEqual(entries.first?.pipeline, .live)
        try repository.beginJobDeletion(id: job.id, updatedAt: Date())
        XCTAssertTrue(try repository.listActiveHistoryResults().isEmpty)
    }
    func testStartupRecoveryIncludesJobsOlderThanTenThousandEntries() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let sql = """
            WITH RECURSIVE numbers(n) AS (VALUES(0) UNION ALL SELECT n + 1 FROM numbers WHERE n < 10000)
            INSERT INTO jobs(id, created_at, updated_at, state, active_result_revision_id)
            SELECT printf('00000000-0000-0000-0000-%012d', n), n, n,
                   CASE WHEN n = 0 THEN 'capturing' ELSE 'completed' END, NULL FROM numbers;
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
        let oldID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000000"))

        XCTAssertEqual(try repository.interruptOrphanedJobs(updatedAt: Date()), [oldID])
        XCTAssertEqual(try repository.job(id: oldID).state, .interrupted)
        XCTAssertTrue(try repository.interruptOrphanedJobs(updatedAt: Date()).isEmpty)
    }

    func testStartupRecoveryRollsBackAttemptWhenJobUpdateFails() throws {
        let url = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        var job = makeJob()
        job.state = .capturing
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "CREATE TRIGGER fail_recovery BEFORE UPDATE ON jobs BEGIN SELECT RAISE(ABORT, 'injected'); END;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        XCTAssertThrowsError(try repository.interruptOrphanedJobs(updatedAt: Date()))
        XCTAssertEqual(try repository.job(id: job.id).state, .capturing)
        XCTAssertEqual(try repository.attempt(id: attempt.id).state, .running)
    }
    func testNewerDatabaseIsRejectedWithoutChangingItsBytes() throws {
        let url = try temporaryDatabaseURL()
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        let handle = try XCTUnwrap(database)
        XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE future_data(value TEXT); INSERT INTO future_data VALUES ('preserve'); PRAGMA user_version = 999;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(handle), SQLITE_OK)
        let original = try Data(contentsOf: url)

        XCTAssertThrowsError(try SQLiteDictationJobRepository(databaseURL: url))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-wal"))
    }
    func testLegacyHistoryImportPreservesIdentityAndIsIdempotent() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let id = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let records = [
            LegacyTranscriptRecord(
                id: id,
                createdAt: createdAt,
                transcript: "  retained text  ",
                languageCode: "de-AT",
                mode: "streaming"
            )
        ]

        XCTAssertFalse(try repository.didImportLegacyHistory())
        XCTAssertEqual(try repository.importLegacyHistory(records), 1)
        XCTAssertTrue(try repository.didImportLegacyHistory())
        XCTAssertEqual(try repository.importLegacyHistory(records), 0)

        let job = try repository.job(id: id)
        XCTAssertEqual(job.state, .completed)
        XCTAssertEqual(job.createdAt, createdAt)
        let revision = try XCTUnwrap(repository.resultRevisions(jobID: id).first)
        XCTAssertEqual(revision.transcript, "retained text")
        XCTAssertTrue(revision.isActive)
        let attempt = try XCTUnwrap(repository.listAttempts(jobID: id).first)
        XCTAssertEqual(attempt.pipeline, .live)
        XCTAssertEqual(attempt.configuration.languageCode, "de-AT")
        XCTAssertEqual(try repository.listJobs(limit: 10).count, 1)
    }

    func testLegacyHistoryImportRejectsConflictingContentForExistingID() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        _ = try repository.appendResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "canonical text",
            createdAt: job.createdAt
        )
        let legacyRecord = LegacyTranscriptRecord(
            id: job.id,
            createdAt: job.createdAt,
            transcript: "different legacy text",
            languageCode: "de-AT",
            mode: "streaming"
        )

        XCTAssertThrowsError(try repository.importLegacyHistory([legacyRecord]))
        XCTAssertFalse(try repository.didImportLegacyHistory())
        XCTAssertEqual(try repository.resultRevisions(jobID: job.id).first?.transcript, "canonical text")
    }

    func testRepeatedLegacyImportRejectsOldWriterChangesAndAcceptsPriorRevision() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let record = LegacyTranscriptRecord(
            id: UUID(), createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            transcript: "Original", languageCode: "de", mode: "finalize")
        XCTAssertEqual(try repository.importLegacyHistory([record]), 1)
        let source = try XCTUnwrap(repository.listAttempts(jobID: record.id).first)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: record.id, pipeline: .reprocess, state: .running,
            configuration: source.configuration, createdAt: Date(), updatedAt: Date(),
            checkpointStage: DictationProcessingCheckpointStage.asr.rawValue,
            checkpointOffset: 0, failureMessage: nil)
        try repository.beginAttempt(attempt, updatedAt: Date())
        let revised = try repository.appendResultRevision(
            jobID: record.id, attemptID: attempt.id, transcript: "Aktuelle Version", createdAt: Date())
        try repository.activateResultRevision(jobID: record.id, revisionID: revised.id)

        XCTAssertEqual(try repository.importLegacyHistory([record]), 0)
        let changed = LegacyTranscriptRecord(
            id: record.id, createdAt: record.createdAt, transcript: "Ältere App hat dies geändert",
            languageCode: record.languageCode, mode: record.mode)
        let newRecord = LegacyTranscriptRecord(
            id: UUID(), createdAt: record.createdAt, transcript: "Neuer alter Eintrag",
            languageCode: record.languageCode, mode: record.mode)
        XCTAssertThrowsError(try repository.importLegacyHistory([changed]))
        XCTAssertThrowsError(try repository.importLegacyHistory([newRecord]))
        let revisions = try repository.resultRevisions(jobID: record.id)
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "Aktuelle Version")
        XCTAssertThrowsError(try repository.job(id: newRecord.id))
    }

    func testJobsAndAttemptsSurviveCloseAndReopen() throws {
        let databaseURL = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)

        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            try repository.createJob(job)
            try repository.createAttempt(attempt)
        }

        let reopened = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        XCTAssertEqual(try reopened.job(id: job.id), job)
        XCTAssertEqual(try reopened.attempt(id: attempt.id), attempt)
        XCTAssertEqual(try reopened.listAttempts(jobID: job.id), [attempt])
        XCTAssertEqual(try reopened.listJobs(limit: 10), [job])
    }

    func testJobIDQueriesAvoidLoadingJobsAndCanFilterDeletionState() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let retainedJob = makeJob()
        let deletingJob = DictationJob(
            id: UUID(),
            createdAt: retainedJob.createdAt.addingTimeInterval(1),
            updatedAt: retainedJob.updatedAt.addingTimeInterval(1),
            state: .deleting,
            activeResultRevisionID: nil)
        try repository.createJob(retainedJob)
        try repository.createJob(deletingJob)

        XCTAssertEqual(try repository.listJobIDs(), Set([retainedJob.id, deletingJob.id]))
        XCTAssertEqual(try repository.listJobIDs(state: .deleting), [deletingJob.id])
    }

    func testAtomicJobAndAttemptCreationSurvivesCloseAndReopen() throws {
        let databaseURL = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)

        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
        }

        let reopened = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        XCTAssertEqual(try reopened.job(id: job.id), job)
        XCTAssertEqual(try reopened.attempt(id: attempt.id), attempt)
    }

    func testAtomicJobAndAttemptCreationRollsBackJobOnAttemptConflict() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let existingJob = makeJob()
        let existingAttempt = makeAttempt(jobID: existingJob.id)
        try repository.createJobAndAttempt(job: existingJob, attempt: existingAttempt)

        let newJob = makeJob()
        let conflictingAttempt = DictationProcessingAttempt(
            id: existingAttempt.id,
            jobID: newJob.id,
            pipeline: existingAttempt.pipeline,
            state: existingAttempt.state,
            configuration: existingAttempt.configuration,
            createdAt: existingAttempt.createdAt,
            updatedAt: existingAttempt.updatedAt,
            checkpointStage: existingAttempt.checkpointStage,
            checkpointOffset: existingAttempt.checkpointOffset,
            failureMessage: existingAttempt.failureMessage
        )

        XCTAssertThrowsError(try repository.createJobAndAttempt(job: newJob, attempt: conflictingAttempt)) { error in
            XCTAssertEqual(error as? JobPersistenceError, .idempotencyConflict(entity: "attempt", id: existingAttempt.id))
        }
        XCTAssertThrowsError(try repository.job(id: newJob.id))
        XCTAssertEqual(try repository.job(id: existingJob.id), existingJob)
        XCTAssertEqual(try repository.attempt(id: existingAttempt.id), existingAttempt)
    }

    func testBeginAttemptTransitionsJobAndRollsBackStateOnAttemptConflict() throws {
        let databaseURL = try temporaryDatabaseURL()
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let job = makeJob()
        try repository.createJob(job)
        let attempt = makeAttempt(jobID: job.id)

        try repository.beginAttempt(attempt, updatedAt: Date(timeIntervalSince1970: 1_700_000_010))
        XCTAssertEqual(try repository.job(id: job.id).state, .processing)
        XCTAssertEqual(try repository.attempt(id: attempt.id), attempt)

        var failedJob = try repository.job(id: job.id)
        failedJob.state = .failed
        try repository.updateJob(failedJob)
        let conflictingAttempt = DictationProcessingAttempt(
            id: attempt.id,
            jobID: attempt.jobID,
            pipeline: attempt.pipeline,
            state: .failed,
            configuration: attempt.configuration,
            createdAt: attempt.createdAt,
            updatedAt: attempt.updatedAt.addingTimeInterval(1),
            checkpointStage: attempt.checkpointStage,
            checkpointOffset: attempt.checkpointOffset,
            failureMessage: attempt.failureMessage
        )

        XCTAssertThrowsError(try repository.beginAttempt(conflictingAttempt, updatedAt: Date()))
        XCTAssertEqual(try repository.job(id: job.id).state, .failed)
    }

    func testBeginAttemptCannotReopenJobMarkedForDeletion() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        try repository.createJob(job)
        try repository.beginJobDeletion(id: job.id, updatedAt: job.updatedAt.addingTimeInterval(1))

        XCTAssertThrowsError(
            try repository.beginAttempt(makeAttempt(jobID: job.id), updatedAt: Date())
        ) { error in
            guard let persistenceError = error as? JobPersistenceError,
                  case .invalidData(let message) = persistenceError else {
                return XCTFail("Expected a deleting-job persistence error, got \(error).")
            }
            XCTAssertTrue(message.contains("wird gelöscht"))
        }

        XCTAssertEqual(try repository.job(id: job.id).state, .deleting)
        XCTAssertTrue(try repository.listAttempts(jobID: job.id).isEmpty)
    }

    func testCheckpointAfterInterruptionPreservesStateAndCannotMoveBackwards() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        try repository.transitionJobAndAttempt(
            jobID: job.id, attemptID: attempt.id, jobState: .interrupted,
            attemptState: .interrupted, checkpointStage: nil,
            failureMessage: "interrupted", updatedAt: Date())
        try repository.updateAudioCheckpoint(attemptID: attempt.id, sampleOffset: 32_000, updatedAt: Date())

        let saved = try repository.attempt(id: attempt.id)
        XCTAssertEqual(saved.state, .interrupted)
        XCTAssertEqual(saved.failureMessage, "interrupted")
        XCTAssertEqual(saved.checkpointOffset, 32_000)
        XCTAssertEqual(try repository.job(id: job.id).state, .interrupted)
        XCTAssertThrowsError(try repository.updateAudioCheckpoint(
            attemptID: attempt.id, sampleOffset: 16_000, updatedAt: Date()))
        XCTAssertEqual(try repository.attempt(id: attempt.id).checkpointOffset, 32_000)
    }

    func testASRCheckpointRoundTripsAndCannotBeRegressedByAudioOrAttemptUpdates() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)

        try repository.saveASRCheckpoint(
            attemptID: attempt.id,
            transcript: "Erkannter Text",
            recognizedLanguageCode: "de-AT",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_010)
        )

        var loaded = try repository.attempt(id: attempt.id)
        XCTAssertEqual(loaded.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)
        XCTAssertEqual(loaded.asrTranscript, "Erkannter Text")
        XCTAssertEqual(loaded.recognizedLanguageCode, "de-AT")
        XCTAssertEqual(try repository.listAttempts(jobID: job.id).first, loaded)

        loaded.checkpointStage = "audio"
        loaded.asrTranscript = nil
        loaded.recognizedLanguageCode = nil
        try repository.updateAttempt(loaded)
        XCTAssertThrowsError(try repository.updateAudioCheckpoint(
            attemptID: attempt.id, sampleOffset: 32_000, updatedAt: Date()))

        loaded = try repository.attempt(id: attempt.id)
        XCTAssertEqual(loaded.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)
        XCTAssertEqual(loaded.asrTranscript, "Erkannter Text")
        XCTAssertEqual(loaded.recognizedLanguageCode, "de-AT")
        XCTAssertEqual(loaded.checkpointOffset, attempt.checkpointOffset)
    }

    func testASRCheckpointRejectsJobMarkedForDeletion() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        try repository.beginJobDeletion(id: job.id, updatedAt: Date())

        XCTAssertThrowsError(try repository.saveASRCheckpoint(
            attemptID: attempt.id,
            transcript: "must not persist",
            recognizedLanguageCode: "de",
            updatedAt: Date()))
        let stored = try repository.attempt(id: attempt.id)
        XCTAssertNil(stored.asrTranscript)
        XCTAssertNil(stored.recognizedLanguageCode)
        XCTAssertEqual(stored.checkpointStage, attempt.checkpointStage)
    }

    func testJobTransitionRollsBackWhenAttemptBelongsToAnotherJob() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let firstJob = makeJob()
        let secondJob = makeJob()
        let secondAttempt = makeAttempt(jobID: secondJob.id)
        try repository.createJob(firstJob)
        try repository.createJobAndAttempt(job: secondJob, attempt: secondAttempt)

        XCTAssertThrowsError(try repository.transitionJobAndAttempt(
            jobID: firstJob.id, attemptID: secondAttempt.id, jobState: .failed,
            attemptState: .failed, checkpointStage: nil,
            failureMessage: "error", updatedAt: Date()))
        XCTAssertEqual(try repository.job(id: firstJob.id), firstJob)
        XCTAssertEqual(try repository.attempt(id: secondAttempt.id), secondAttempt)
    }

    #if os(macOS)
    func testDatabaseDirectoryAndFileAreOwnerOnly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JobPersistencePermissions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        let databaseURL = directory.appendingPathComponent("jobs.sqlite")

        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            withExtendedLifetime(repository) {}
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: databaseURL.path)
        do {
            let reopenedRepository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            withExtendedLifetime(reopenedRepository) {}
        }

        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let databaseAttributes = try FileManager.default.attributesOfItem(atPath: databaseURL.path)
        XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((databaseAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    #endif

    func testRepeatedIDsAreIdempotentAndConflictingReuseIsRejected() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJob(job)
        try repository.createAttempt(attempt)

        XCTAssertNoThrow(try repository.createJob(job))
        XCTAssertNoThrow(try repository.createAttempt(attempt))
        let conflictingJob = DictationJob(
            id: job.id,
            createdAt: job.createdAt,
            updatedAt: job.updatedAt.addingTimeInterval(5),
            state: .failed,
            activeResultRevisionID: nil
        )
        XCTAssertThrowsError(try repository.createJob(conflictingJob)) { error in
            XCTAssertEqual(error as? JobPersistenceError, .idempotencyConflict(entity: "job", id: job.id))
        }
        XCTAssertEqual(try repository.listJobs(limit: 10), [job])
        XCTAssertEqual(try repository.attempt(id: attempt.id), attempt)
    }

    func testConfigurationSnapshotEncodingRoundTripPreservesAudioAndASROptions() throws {
        let snapshot = makeAttempt(jobID: UUID()).configuration

        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(DictationConfigurationSnapshot.self, from: encoded)

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.snapshotSchemaVersion, 3)
        XCTAssertEqual(decoded.dictionaryTerms, ["Cortexa", "Cortex Audio"])
        XCTAssertEqual(decoded.audioProcessing, SnapshotAudioProcessingOptions(
            inputLevelCompensationEnabled: true,
            silenceRemovalEnabled: true,
            dynamicNormalizationEnabled: false,
            noiseSuppressionLevel: 0.73
        ))
        XCTAssertEqual(decoded.asrOptions, SnapshotASROptions(
            effectiveLatencyProfile: "quality",
            effectiveThreadCount: 7,
            effectiveBeamSize: 4,
            effectiveChunkMilliseconds: 560,
            maximumRecordingDurationSeconds: 1_440
        ))
        XCTAssertTrue(decoded.hasCompleteReprocessingOptions)
        let encodedObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(encodedObject["legacyDictionaryTerms"])
        XCTAssertNil(encodedObject["aiPromptContext"])
        XCTAssertNil(encodedObject["livePromptContext"])
        XCTAssertNil(encodedObject["finalPromptContext"])
        XCTAssertNotNil(encodedObject["audioProcessing"])
        XCTAssertNotNil(encodedObject["asrOptions"])
    }

    func testResultRevisionsAreTransactionalVersionedAndKeepOneActive() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJob(job)
        try repository.createAttempt(attempt)

        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let first = try repository.appendResultRevision(
            jobID: job.id, attemptID: attempt.id, transcript: "First", createdAt: firstDate
        )
        let secondDate = Date(timeIntervalSince1970: 1_700_000_100)
        let second = try repository.appendResultRevision(
            jobID: job.id, attemptID: attempt.id, transcript: "Reprocessed", createdAt: secondDate
        )

        XCTAssertEqual(first.version, 1)
        XCTAssertEqual(second.version, 2)
        XCTAssertFalse(second.isActive)
        XCTAssertThrowsError(try repository.activateResultRevision(jobID: job.id, revisionID: UUID()))
        XCTAssertEqual(try repository.job(id: job.id).activeResultRevisionID, first.id)
        try repository.activateResultRevision(jobID: job.id, revisionID: second.id)
        XCTAssertFalse(try XCTUnwrap(repository.resultRevisions(jobID: job.id).first).isActive)
        XCTAssertTrue(try XCTUnwrap(repository.resultRevisions(jobID: job.id).last).isActive)
        XCTAssertEqual(try repository.job(id: job.id).activeResultRevisionID, second.id)
        XCTAssertEqual(try repository.job(id: job.id).state, .completed)
        let completedAttempt = try repository.attempt(id: attempt.id)
        XCTAssertEqual(completedAttempt.state, .succeeded)
        XCTAssertEqual(completedAttempt.updatedAt, secondDate)
    }

    func testSuccessfulResultRevisionAtomicallyClearsIntermediateASRCheckpoint() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        try repository.saveASRCheckpoint(
            attemptID: attempt.id,
            transcript: "intermediate ASR",
            recognizedLanguageCode: "de-AT",
            updatedAt: Date()
        )

        _ = try repository.appendResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "final result",
            createdAt: Date(timeIntervalSince1970: 1_700_000_020)
        )

        let completed = try repository.attempt(id: attempt.id)
        XCTAssertEqual(completed.state, .succeeded)
        XCTAssertNil(completed.asrTranscript)
        XCTAssertNil(completed.recognizedLanguageCode)
    }

    func testVersionFourMigrationAddsNullableASRCheckpointColumnsAndVerifiedBackup() throws {
        let url = try temporaryDatabaseURL()
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            try repository.createJobAndAttempt(job: job, attempt: attempt)
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(database, "ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; ALTER TABLE result_revisions DROP COLUMN delivery_failure_detail; ALTER TABLE result_revisions DROP COLUMN delivery_status; ALTER TABLE attempts DROP COLUMN recognized_language_code; ALTER TABLE attempts DROP COLUMN asr_transcript; PRAGMA user_version = 4;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        let migrated = try SQLiteDictationJobRepository(databaseURL: url)
        let migratedAttempt = try migrated.attempt(id: attempt.id)
        XCTAssertEqual(migratedAttempt, attempt)
        XCTAssertNil(migratedAttempt.asrTranscript)
        XCTAssertNil(migratedAttempt.recognizedLanguageCode)

        let backupDirectory = url.deletingLastPathComponent().appendingPathComponent("sqlite-schema-backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertTrue(backups[0].lastPathComponent.hasPrefix("schema-v4-"))
    }

    func testDeleteCascadesToAttemptsAndResults() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJob(job)
        try repository.createAttempt(attempt)
        _ = try repository.appendResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "Delete me",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        try repository.beginJobDeletion(id: job.id, updatedAt: job.updatedAt.addingTimeInterval(1))
        try repository.deleteJob(id: job.id)

        XCTAssertThrowsError(try repository.job(id: job.id))
        XCTAssertThrowsError(try repository.attempt(id: attempt.id))
        XCTAssertTrue(try repository.resultRevisions(jobID: job.id).isEmpty)
    }

    func testDeleteRejectsActiveJobAndPreservesIt() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        try repository.createJob(job)

        XCTAssertThrowsError(try repository.deleteJob(id: job.id)) { error in
            XCTAssertEqual(
                error as? JobPersistenceError,
                .invalidData("Job \(job.id.uuidString) cannot be deleted while in state '\(job.state.rawValue)'; begin deletion first.")
            )
        }
        XCTAssertEqual(try repository.job(id: job.id), job)

        let missingJobID = UUID()
        XCTAssertThrowsError(try repository.deleteJob(id: missingJobID)) { error in
            XCTAssertEqual(error as? JobPersistenceError, .notFound(entity: "job", id: missingJobID))
        }
    }

    func testDeletingJobCannotBeReactivatedOrReceiveNewAttemptsOrResults() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJob(job)
        try repository.createAttempt(attempt)

        try repository.beginJobDeletion(id: job.id, updatedAt: job.updatedAt.addingTimeInterval(1))
        try repository.beginJobDeletion(id: job.id, updatedAt: job.updatedAt.addingTimeInterval(2))
        XCTAssertEqual(try repository.job(id: job.id).state, .deleting)

        var lateJobUpdate = try repository.job(id: job.id)
        lateJobUpdate.state = .completed
        XCTAssertThrowsError(try repository.updateJob(lateJobUpdate))

        let lateAttempt = makeAttempt(jobID: job.id)
        XCTAssertThrowsError(try repository.createAttempt(lateAttempt))
        XCTAssertThrowsError(
            try repository.appendResultRevision(
                jobID: job.id,
                attemptID: attempt.id,
                transcript: "Late result",
                createdAt: Date()
            )
        )
        XCTAssertTrue(try repository.resultRevisions(jobID: job.id).isEmpty)

        try repository.deleteJob(id: job.id)
        XCTAssertThrowsError(try repository.job(id: job.id))
    }

    func testBackupAndRestorePreserveCommittedJobsAndResultRevisions() throws {
        let databaseURL = try temporaryDatabaseURL()
        let directory = databaseURL.deletingLastPathComponent()
        let backupURL = directory.appendingPathComponent("jobs-backup.sqlite")
        let restoredURL = directory.appendingPathComponent("jobs-restored.sqlite")
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let job = makeJob()
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        let revision = try repository.appendResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "Persisted before backup",
            createdAt: Date(timeIntervalSince1970: 1_700_000_010))

        XCTAssertNoThrow(try repository.checkpointWAL())
        try repository.backup(to: backupURL)
        try SQLiteDictationJobRepository.restoreBackup(from: backupURL, to: restoredURL)

        let restored = try SQLiteDictationJobRepository(databaseURL: restoredURL)
        XCTAssertEqual(try restored.job(id: job.id), try repository.job(id: job.id))
        XCTAssertEqual(try restored.attempt(id: attempt.id), try repository.attempt(id: attempt.id))
        XCTAssertEqual(try restored.resultRevisions(jobID: job.id), [revision])
        XCTAssertThrowsError(
            try SQLiteDictationJobRepository.restoreBackup(from: backupURL, to: restoredURL))
    }

    func testFailedRevisionAppendRollsBackWithoutChangingJob() throws {
        let repository = try SQLiteDictationJobRepository(databaseURL: temporaryDatabaseURL())
        let job = makeJob()
        try repository.createJob(job)

        XCTAssertThrowsError(try repository.appendResultRevision(
            jobID: job.id,
            attemptID: UUID(),
            transcript: "Must not persist",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        XCTAssertEqual(try repository.job(id: job.id), job)
        XCTAssertTrue(try repository.resultRevisions(jobID: job.id).isEmpty)
    }

    private func createVersionThreeDatabase(at url: URL, job: DictationJob) throws {
        try createVersionThreeDatabase(at: url, job: job, attempt: nil)
    }

    private func createVersionThreeDatabase(
        at url: URL,
        job: DictationJob,
        attempt: DictationProcessingAttempt?
    ) throws {
        do {
            let repository = try SQLiteDictationJobRepository(databaseURL: url)
            if let attempt {
                try repository.createJobAndAttempt(job: job, attempt: attempt)
            } else {
                try repository.createJob(job)
            }
        }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let sql = """
            ALTER TABLE attempts DROP COLUMN source_result_revision_id; DROP INDEX jobs_history_order_idx; DROP INDEX attempts_latest_idx; ALTER TABLE jobs DROP COLUMN first_completed_at; ALTER TABLE result_revisions DROP COLUMN delivery_failure_detail;
            ALTER TABLE result_revisions DROP COLUMN delivery_status;
            ALTER TABLE attempts DROP COLUMN recognized_language_code;
            ALTER TABLE attempts DROP COLUMN asr_transcript;
            DROP TRIGGER jobs_deletion_is_terminal;
            DROP TRIGGER attempts_reject_deleting_jobs;
            DROP TRIGGER results_reject_deleting_jobs;
            PRAGMA user_version = 3;
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
    }

    private func temporaryDatabaseURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JobPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("jobs.sqlite")
    }

    private func databaseSchemaVersion(at url: URL) throws -> Int {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        let query = try XCTUnwrap(statement)
        defer { sqlite3_finalize(query) }
        XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
        return Int(sqlite3_column_int(query, 0))
    }

    private func resultRevisionColumnNames(at url: URL) throws -> Set<String> {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, "PRAGMA table_info(result_revisions)", -1, &statement, nil), SQLITE_OK)
        let query = try XCTUnwrap(statement)
        defer { sqlite3_finalize(query) }
        var names: Set<String> = []
        while sqlite3_step(query) == SQLITE_ROW {
            if let name = sqlite3_column_text(query, 1) {
                names.insert(String(cString: name))
            }
        }
        return names
    }

    private func persistedSnapshotData(databaseURL: URL) throws -> Data {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(database, "SELECT config_snapshot FROM attempts LIMIT 1", -1, &statement, nil),
            SQLITE_OK)
        let query = try XCTUnwrap(statement)
        defer { sqlite3_finalize(query) }
        XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
        let count = Int(sqlite3_column_bytes(query, 0))
        let bytes = try XCTUnwrap(sqlite3_column_blob(query, 0))
        return Data(bytes: bytes, count: count)
    }

    private func assertPromptContextAbsentFromSQLiteArtifacts(databaseURL: URL) throws {
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let artifactURLs = [databaseURL, walURL].filter { FileManager.default.fileExists(atPath: $0.path) }
        for artifactURL in artifactURLs {
            let bytes = try Data(contentsOf: artifactURL)
            XCTAssertFalse(bytes.contains(utf8: "Historischer Kontext für Live- und Finaltext"), artifactURL.path)
            XCTAssertFalse(bytes.contains(utf8: "aiPromptContext"), artifactURL.path)
            XCTAssertFalse(bytes.contains(utf8: "livePromptContext"), artifactURL.path)
            XCTAssertFalse(bytes.contains(utf8: "finalPromptContext"), artifactURL.path)
        }
    }

    private func makeJob() -> DictationJob {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return DictationJob(
            id: UUID(), createdAt: now, updatedAt: now,
            state: .interrupted, activeResultRevisionID: nil
        )
    }

    private func makeAttempt(jobID: UUID) -> DictationProcessingAttempt {
        let now = Date(timeIntervalSince1970: 1_700_000_001)
        let aiOptions = SnapshotAIOptions(
            enabled: false,
            applyDuringLiveInsertion: false,
            applyToFinalResult: true,
            revisionGoal: "cleanup",
            formattingMode: "asSpoken",
            writingStyle: "none",
            salutation: "none",
            cleanupEnabled: true,
            cleanupIntensity: 0.5,
            toneAdjustmentEnabled: false,
            salutationAdjustmentEnabled: false,
            formatAdaptationEnabled: false
        )
        let snapshot = DictationConfigurationSnapshot(
            snapshotSchemaVersion: 3,
            pipelineVersion: 1,
            modelProviderID: "local",
            modelID: "whisper-small",
            modelRevision: "sha256:revision",
            languageCode: "de-AT",
            translationEnabled: false,
            preprocessingVersion: 1,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: true,
                silenceRemovalEnabled: true,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0.73
            ),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: "quality",
                effectiveThreadCount: 7,
                effectiveBeamSize: 4,
                effectiveChunkMilliseconds: 560,
                maximumRecordingDurationSeconds: 1_440
            ),
            aiProviderID: nil,
            aiModelID: nil,
            snippetRules: [SnapshotSnippetRule(
                id: UUID(), trigger: "test", replacement: "passed",
                caseSensitive: false, localeIdentifier: "de-AT"
            )],
            dictionaryTerms: ["Cortexa", "Cortex Audio"],
            aiOptions: aiOptions,
            asrPrompt: "Cortexa"
        )
        return DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .live, state: .running,
            configuration: snapshot, createdAt: now, updatedAt: now,
            checkpointStage: "transcription", checkpointOffset: 16_000, failureMessage: nil
        )
    }
}

private extension Data {
    func contains(utf8 string: String) -> Bool {
        range(of: Data(string.utf8)) != nil
    }
}
