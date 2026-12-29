import Foundation
import SQLite3
import SnippetCore

struct SQLiteJobSchemaMigrator {
    private let database: OpaquePointer
    private let schemaBackupStore: SQLiteSchemaBackupStore

    init(database: OpaquePointer, schemaBackupStore: SQLiteSchemaBackupStore) {
        self.database = database
        self.schemaBackupStore = schemaBackupStore
    }

    func migrate() throws {
        var version = try { () throws -> Int in
            let statement = try prepare("PRAGMA user_version")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseError("read schema version") }
            return Int(sqlite3_column_int(statement, 0))
        }()
        guard version <= 11 else {
            throw JobPersistenceError.invalidData("Database schema version \(version) is newer than this app supports.")
        }
        try verifyDatabaseIntegrity()
        try schemaBackupStore.sanitizeExistingSchemaMigrationBackups()
        try execute("PRAGMA foreign_keys = ON", operation: "enable foreign keys")
        try verifyForeignKeyIntegrity()

        if version > 0 && version < 11 {
            let directory = schemaBackupStore.schemaMigrationBackupDirectory()
            let backupURL = directory.appendingPathComponent("schema-v\(version)-\(UUID().uuidString).sqlite")
            let pendingBackupURL = backupURL.appendingPathExtension("pending")
            do {
                try SQLiteDatabaseSnapshot.copy(source: database, to: pendingBackupURL)
                try SQLiteDatabaseSnapshot.removePersistedPromptContexts(from: pendingBackupURL)
                try schemaBackupStore.removeSchemaMigrationBackupSidecars(at: pendingBackupURL)
                try FileManager.default.moveItem(at: pendingBackupURL, to: backupURL)
                try SecurePersistence.hardenFileIfPresent(at: backupURL)
            } catch let backupError {
                do {
                    try schemaBackupStore.removeSchemaMigrationBackupArtifacts(at: pendingBackupURL)
                    try schemaBackupStore.removeSchemaMigrationBackupArtifacts(at: backupURL)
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

        if version == 8 {
            try execute("""
                BEGIN IMMEDIATE;
                ALTER TABLE jobs ADD COLUMN first_completed_at REAL;
                -- Historical revisions may be partial. Start retention no earlier than
                -- migration time or any later known timestamp. Jobs without a valid
                -- active result keep NULL and are excluded from automatic cleanup.
                UPDATE jobs SET first_completed_at = MAX(
                    CAST(strftime('%s', 'now') AS REAL), created_at, updated_at,
                    COALESCE((SELECT MAX(created_at) FROM result_revisions WHERE job_id = jobs.id), 0)
                ) WHERE state = 'completed' AND EXISTS (
                    SELECT 1 FROM result_revisions WHERE id = jobs.active_result_revision_id
                        AND job_id = jobs.id AND is_active = 1
                );
                CREATE INDEX IF NOT EXISTS jobs_history_order_idx ON jobs(created_at DESC, id);
                CREATE INDEX IF NOT EXISTS attempts_latest_idx ON attempts(job_id, updated_at DESC, created_at DESC, id);
                PRAGMA user_version = 9;
                COMMIT;
                """, operation: "migrate jobs v9")
            version = 9
        }

        if version == 9 {
            try execute("""
                BEGIN IMMEDIATE;
                UPDATE jobs SET first_completed_at = MAX(
                    CAST(strftime('%s', 'now') AS REAL), created_at, updated_at,
                    COALESCE(first_completed_at, 0),
                    COALESCE((SELECT MAX(created_at) FROM result_revisions WHERE job_id = jobs.id), 0)
                ) WHERE state = 'completed' AND EXISTS (
                    SELECT 1 FROM result_revisions WHERE id = jobs.active_result_revision_id
                        AND job_id = jobs.id AND is_active = 1
                );
                UPDATE jobs SET first_completed_at = NULL WHERE state != 'completed' OR NOT EXISTS (
                    SELECT 1 FROM result_revisions WHERE id = jobs.active_result_revision_id
                        AND job_id = jobs.id AND is_active = 1
                );
                DROP INDEX IF EXISTS jobs_history_order_idx;
                CREATE INDEX jobs_history_order_idx ON jobs(created_at DESC, id);
                CREATE INDEX IF NOT EXISTS attempts_latest_idx ON attempts(job_id, updated_at DESC, created_at DESC, id);
                PRAGMA user_version = 10;
                COMMIT;
                """, operation: "migrate jobs v10")
            version = 10
        }
        if version == 10 {
            try execute("""
                BEGIN IMMEDIATE;
                ALTER TABLE attempts ADD COLUMN source_result_revision_id TEXT;
                PRAGMA user_version = 11;
                COMMIT;
                """, operation: "migrate jobs v11")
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
                code: result, message: String(cString: sqlite3_errmsg(database)), operation: operation)
        }
    }

    private func databaseError(_ operation: String) -> JobPersistenceError {
        JobPersistenceError.database(
            code: sqlite3_errcode(database), message: String(cString: sqlite3_errmsg(database)), operation: operation)
    }

    private func bind(_ value: String, at index: Int32, to statement: OpaquePointer, operation: String) throws {
        let result = sqlite3_bind_text(statement, index, value, -1, transient)
        guard result == SQLITE_OK else { throw databaseError(operation) }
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

    private var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}
