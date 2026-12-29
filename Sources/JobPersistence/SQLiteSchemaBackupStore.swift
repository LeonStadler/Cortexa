import Foundation

struct SQLiteSchemaBackupStore {
    private let databaseURL: URL

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    func schemaMigrationBackupDirectory() -> URL {
        databaseURL.deletingLastPathComponent()
            .appendingPathComponent("sqlite-schema-backups", isDirectory: true)
    }

    func sanitizeExistingSchemaMigrationBackups() throws {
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

    func removeSchemaMigrationBackupArtifacts(at backupURL: URL) throws {
        let fileManager = FileManager.default
        for path in [backupURL.path, backupURL.path + "-wal", backupURL.path + "-shm", backupURL.path + "-journal"] {
            guard fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(atPath: path)
        }
    }

    func removeSchemaMigrationBackupSidecars(at backupURL: URL) throws {
        let fileManager = FileManager.default
        for path in [backupURL.path + "-wal", backupURL.path + "-shm", backupURL.path + "-journal"] {
            guard fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(atPath: path)
        }
    }

    func removeSchemaMigrationBackups() throws {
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
}
