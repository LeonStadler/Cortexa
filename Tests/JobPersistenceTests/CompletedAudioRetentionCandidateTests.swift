import Foundation
import SQLite3
import XCTest
@testable import JobPersistence

final class CompletedAudioRetentionCandidateTests: XCTestCase {
    func testCandidatesContainOnlyCompletedJobsAndFirstCompletionTimestamps() throws {
        let databaseURL = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: databaseURL.deletingLastPathComponent()) }
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)

        let completedJob = makeJob(state: .interrupted)
        let completedAttempt = makeAttempt(jobID: completedJob.id)
        try repository.createJobAndAttempt(job: completedJob, attempt: completedAttempt)
        let first = try repository.appendResultRevision(
            jobID: completedJob.id,
            attemptID: completedAttempt.id,
            transcript: "historical transcript that the query should not load",
            createdAt: Date(timeIntervalSince1970: 1_700_000_010))
        let activeRevision = try repository.appendResultRevision(
            jobID: completedJob.id,
            attemptID: completedAttempt.id,
            transcript: "active transcript",
            createdAt: Date(timeIntervalSince1970: 1_700_000_020))

        try repository.activateResultRevision(jobID: completedJob.id, revisionID: activeRevision.id)
        let completedWithoutRevision = makeJob(state: .completed)
        try repository.createJob(completedWithoutRevision)

        let failedJob = makeJob(state: .failed)
        try repository.createJob(failedJob)

        let candidates = try repository.listCompletedAudioRetentionCandidates()
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.jobID, $0) })

        XCTAssertEqual(Set(byID.keys), [completedJob.id, completedWithoutRevision.id])
        XCTAssertEqual(byID[completedJob.id]?.firstCompletedAt, first.createdAt)
        XCTAssertNil(byID[completedWithoutRevision.id]?.firstCompletedAt)
        XCTAssertNil(byID[failedJob.id])
    }

    func testRetentionCandidateQueryUsesStateOrderedIndexFromSchemaMigration() throws {
        let databaseURL = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: databaseURL.deletingLastPathComponent()) }
        _ = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let queryPlan = try explainRetentionCandidateQuery(databaseURL: databaseURL)

        XCTAssertTrue(queryPlan.contains { $0.contains("jobs_state_created_at_idx") }, queryPlan.joined(separator: "\n"))
    }

    func testCandidateRejectsJobPointerToAnInactiveResultRevision() throws {
        let databaseURL = try temporaryDatabaseURL()
        defer { try? FileManager.default.removeItem(at: databaseURL.deletingLastPathComponent()) }
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let job = makeJob(state: .interrupted)
        let attempt = makeAttempt(jobID: job.id)
        try repository.createJobAndAttempt(job: job, attempt: attempt)
        let staleRevision = try repository.appendResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "historical inactive result",
            createdAt: Date(timeIntervalSince1970: 1_700_000_010))
        let activeRevision = try repository.appendResultRevision(
            jobID: job.id,
            attemptID: attempt.id,
            transcript: "active result",
            createdAt: Date(timeIntervalSince1970: 1_700_000_020))
        try repository.activateResultRevision(jobID: job.id, revisionID: activeRevision.id)
        try setJobActiveRevision(staleRevision.id, jobID: job.id, databaseURL: databaseURL)

        let candidate = try XCTUnwrap(repository.listCompletedAudioRetentionCandidates().first)

        XCTAssertEqual(candidate.jobID, job.id)
        XCTAssertNil(candidate.firstCompletedAt)
        XCTAssertFalse(activeRevision.isActive)
    }

    private func setJobActiveRevision(_ revisionID: UUID, jobID: UUID, databaseURL: URL) throws {
        var database: OpaquePointer?
        let openResult = sqlite3_open(databaseURL.path, &database)
        guard openResult == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw NSError(domain: "CompletedAudioRetentionCandidateTests", code: Int(openResult))
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(
            database,
            "UPDATE jobs SET active_result_revision_id = ? WHERE id = ?",
            -1,
            &statement,
            nil)
        guard prepareResult == SQLITE_OK, let statement else {
            throw NSError(domain: "CompletedAudioRetentionCandidateTests", code: Int(prepareResult))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, revisionID.uuidString, -1, sqliteTransientDestructor)
        sqlite3_bind_text(statement, 2, jobID.uuidString, -1, sqliteTransientDestructor)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
    }

    private func explainRetentionCandidateQuery(databaseURL: URL) throws -> [String] {
        var database: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw NSError(domain: "CompletedAudioRetentionCandidateTests", code: Int(openResult))
        }
        defer { sqlite3_close(database) }
        let query = """
            EXPLAIN QUERY PLAN
            SELECT jobs.id, active_result.created_at
            FROM jobs
            LEFT JOIN result_revisions AS active_result
                ON active_result.id = jobs.active_result_revision_id
                AND active_result.job_id = jobs.id
                AND active_result.is_active = 1
            WHERE jobs.state = 'completed'
            ORDER BY jobs.created_at DESC, jobs.id
            """
        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        guard prepareResult == SQLITE_OK, let statement else {
            throw NSError(domain: "CompletedAudioRetentionCandidateTests", code: Int(prepareResult))
        }
        defer { sqlite3_finalize(statement) }
        var details: [String] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return details }
            guard result == SQLITE_ROW, let detail = sqlite3_column_text(statement, 3) else {
                throw NSError(domain: "CompletedAudioRetentionCandidateTests", code: Int(result))
            }
            details.append(String(cString: detail))
        }
    }

    private var sqliteTransientDestructor: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    private func temporaryDatabaseURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CompletedAudioRetentionCandidateTests-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("jobs.sqlite")
    }

    private func makeJob(state: DictationJobState) -> DictationJob {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return DictationJob(
            id: UUID(),
            createdAt: now,
            updatedAt: now,
            state: state,
            activeResultRevisionID: nil)
    }

    private func makeAttempt(jobID: UUID) -> DictationProcessingAttempt {
        let now = Date(timeIntervalSince1970: 1_700_000_001)
        return DictationProcessingAttempt(
            id: UUID(),
            jobID: jobID,
            pipeline: .finalize,
            state: .running,
            configuration: .legacyHistoryImport(languageCode: "en"),
            createdAt: now,
            updatedAt: now,
            checkpointStage: nil,
            checkpointOffset: 0,
            failureMessage: nil)
    }
}
