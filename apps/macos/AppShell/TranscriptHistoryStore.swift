import CryptoKit
import Foundation
import SnippetCore

protocol TranscriptHistoryStoring {
    func load() throws -> [TranscriptHistoryEntry]
    func retireLegacyHistory() throws
    func exportText(entries: [TranscriptHistoryEntry], to destinationURL: URL) throws
}

private enum TranscriptHistoryStoreError: Error, LocalizedError {
    case couldNotQuarantineCorruptedFile(URL, String)
    case backupVerificationFailed

    var errorDescription: String? {
        switch self {
        case let .couldNotQuarantineCorruptedFile(url, reason):
            return "Die beschädigte History-Datei unter \(url.path) konnte nicht gesichert werden: \(reason)"
        case .backupVerificationFailed:
            return "Die History-Sicherung fehlt oder stimmt nicht mit der Quelldatei überein. Die Quelldatei bleibt erhalten."
        }
    }
}

struct TranscriptHistoryStore: TranscriptHistoryStoring {
    let fileURL: URL
    private let fileManager: FileManager

    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    func load() throws -> [TranscriptHistoryEntry] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        let entries: [TranscriptHistoryEntry]
        do {
            entries = try JSONDecoder().decode([TranscriptHistoryEntry].self, from: data)
        } catch let decodingError {
            try quarantineCorruptedHistory(reason: "corrupt", originalError: decodingError)
            return []
        }
        try LegacyHistoryBackup.createVerified(data: data, sourceURL: fileURL, fileManager: fileManager)
        return entries
    }

    func retireLegacyHistory() throws {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        let currentData = try Data(contentsOf: fileURL)
        try LegacyHistoryBackup.verify(data: currentData, sourceURL: fileURL, fileManager: fileManager)
        try fileManager.removeItem(at: fileURL)
    }

    func exportText(entries: [TranscriptHistoryEntry], to destinationURL: URL) throws {
        let output = entries
            .reversed()
            .map { "[\(Self.dateFormatter.string(from: $0.createdAt))] [\($0.mode)] [\($0.languageCode)] \($0.text)" }
            .joined(separator: "\n")
        try output.write(to: destinationURL, atomically: true, encoding: .utf8)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    private func quarantineCorruptedHistory(reason: String, originalError: Error) throws {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw TranscriptHistoryStoreError.couldNotQuarantineCorruptedFile(
                fileURL,
                "Die Quelldatei ist vor dem Quarantäneschritt verschwunden. Ursprünglicher Fehler: \(originalError.localizedDescription)"
            )
        }

        let parent = fileURL.deletingLastPathComponent()
        let timestamp = Int(Date().timeIntervalSince1970)
        let quarantineURL = parent.appendingPathComponent(
            "\(fileURL.lastPathComponent).corrupt-\(reason)-\(timestamp)-\(UUID().uuidString)"
        )

        do {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            try fileManager.moveItem(at: fileURL, to: quarantineURL)
            try SecurePersistence.hardenFileIfPresent(at: quarantineURL, fileManager: fileManager)
        } catch let quarantineError {
            throw TranscriptHistoryStoreError.couldNotQuarantineCorruptedFile(
                fileURL,
                "\(quarantineError.localizedDescription). Ursprünglicher Fehler: \(originalError.localizedDescription)"
            )
        }
    }
}

enum LegacyHistoryBackup {
    private static let directoryName = "legacy-history-backups"

    static func createVerified(data: Data, sourceURL: URL, fileManager: FileManager) throws {
        let destination = backupURL(data: data, sourceURL: sourceURL)
        if !fileManager.fileExists(atPath: destination.path) {
            try SecurePersistence.writeData(data, to: destination, fileManager: fileManager)
        }
        try verify(data: data, sourceURL: sourceURL, fileManager: fileManager)
        try SecurePersistence.hardenFileIfPresent(at: destination, fileManager: fileManager)
    }

    static func verify(data: Data, sourceURL: URL, fileManager: FileManager) throws {
        let destination = backupURL(data: data, sourceURL: sourceURL)
        guard fileManager.fileExists(atPath: destination.path),
              try Data(contentsOf: destination) == data else {
            throw TranscriptHistoryStoreError.backupVerificationFailed
        }
    }

    static func removeAll(sourceURL: URL, fileManager: FileManager) throws {
        let directory = sourceURL.deletingLastPathComponent().appendingPathComponent(directoryName, isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        for url in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            guard name.hasPrefix("history-"), name.hasSuffix(".json") else { continue }
            let digest = name.dropFirst("history-".count).dropLast(".json".count)
            guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { continue }
            try fileManager.removeItem(at: url)
        }
    }

    private static func backupURL(data: Data, sourceURL: URL) -> URL {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return sourceURL.deletingLastPathComponent()
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent("history-\(digest).json")
    }
}
