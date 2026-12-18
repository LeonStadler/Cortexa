import Foundation
import SQLite3
import SnippetCore

enum SQLiteDatabaseSnapshot {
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
        guard version > 0, version <= 10 else {
            throw JobPersistenceError.invalidData("Database snapshot has unsupported schema version \(version).")
        }
    }
}
