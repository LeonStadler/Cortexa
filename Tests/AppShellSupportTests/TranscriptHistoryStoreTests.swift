#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

final class TranscriptHistoryStoreTests: XCTestCase {
    func testLegacyHistoryLoadAndRetirement() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("app_shell_history_round_trip_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("history.json")
        let store = TranscriptHistoryStore(fileURL: fileURL)
        let entries = [
            TranscriptHistoryEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                text: "Hello",
                languageCode: "en",
                mode: "streaming"
            ),
            TranscriptHistoryEntry(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                createdAt: Date(timeIntervalSince1970: 1_700_000_100),
                text: "World",
                languageCode: "de",
                mode: "finalize"
            ),
        ]

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: fileURL, options: [.atomic])
        let original = try Data(contentsOf: fileURL)
        let loaded = try store.load()

        XCTAssertEqual(loaded, entries)
        let backupDirectory = directory.appendingPathComponent("legacy-history-backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(backups.first)), original)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: try XCTUnwrap(backups.first).path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try store.load(), entries)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path).count, 1)
        try store.retireLegacyHistory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(backups.first).path))
    }

    func testRetirementKeepsSourceIfItChangesAfterBackup() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history_changed_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("transcript-history.json")
        let store = TranscriptHistoryStore(fileURL: fileURL)
        try Data("[]".utf8).write(to: fileURL)
        _ = try store.load()
        let changed = Data("[ ]".utf8)
        try changed.write(to: fileURL)

        XCTAssertThrowsError(try store.retireLegacyHistory())
        XCTAssertEqual(try Data(contentsOf: fileURL), changed)
    }

    func testDamagedBackupDoesNotQuarantineValidSource() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history_backup_corrupt_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("transcript-history.json")
        let data = Data("[]".utf8)
        try data.write(to: fileURL)
        let store = TranscriptHistoryStore(fileURL: fileURL)
        _ = try store.load()
        let backupDirectory = directory.appendingPathComponent("legacy-history-backups")
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil).first)
        try Data("broken".utf8).write(to: backup)

        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: fileURL), data)
        XCTAssertThrowsError(try store.retireLegacyHistory())
    }

    func testDeletingHistoryRemovesMigrationBackups() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history_backup_delete_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("transcript-history.json")
        let store = TranscriptHistoryStore(fileURL: fileURL)
        try Data("[]".utf8).write(to: fileURL)
        _ = try store.load()
        try store.retireLegacyHistory()
        let backupDirectory = directory.appendingPathComponent("legacy-history-backups")
        let unrelated = backupDirectory.appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: unrelated)

        try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: directory)).deleteHistoryJob(id: UUID())

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path), ["unrelated.txt"])
    }

    func testDeletingHistoryWhileLegacySourceExistsFailsWithoutRemovingBackup() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history_unmigrated_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("transcript-history.json")
        try Data("[]".utf8).write(to: fileURL)
        _ = try TranscriptHistoryStore(fileURL: fileURL).load()
        let backupDirectory = directory.appendingPathComponent("legacy-history-backups")

        XCTAssertThrowsError(try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: directory)).deleteHistoryJob(id: UUID()))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path).count, 1)
    }

    func testLoadQuarantinesCorruptedStoreAndReturnsEmptyArray() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("app_shell_history_corrupt_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("history.json")
        let store = TranscriptHistoryStore(fileURL: fileURL)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: fileURL, options: [.atomic])

        let loaded = try store.load()

        XCTAssertEqual(loaded, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let quarantineFiles = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("history.json.corrupt-") }
        XCTAssertEqual(quarantineFiles.count, 1)
    }

    func testExportTextUsesReverseChronologicalOrder() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("app_shell_history_export_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fileURL = directory.appendingPathComponent("history.json")
        let exportURL = directory.appendingPathComponent("export.txt")
        let store = TranscriptHistoryStore(fileURL: fileURL)
        let older = TranscriptHistoryEntry(
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            text: "old",
            languageCode: "en",
            mode: "streaming"
        )
        let newer = TranscriptHistoryEntry(
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            text: "new",
            languageCode: "de",
            mode: "finalize"
        )

        try store.exportText(entries: [older, newer], to: exportURL)
        let output = try String(contentsOf: exportURL, encoding: .utf8)
        let lines = output.split(separator: "\n")

        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("new"))
        XCTAssertTrue(lines[1].contains("old"))
    }
}
#endif
