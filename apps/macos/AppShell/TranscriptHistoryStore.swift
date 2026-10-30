import Foundation
import SnippetCore

protocol TranscriptHistoryStoring {
    func load() throws -> [TranscriptHistoryEntry]
    func retireLegacyHistory() throws
    func exportText(entries: [TranscriptHistoryEntry], to destinationURL: URL) throws
}

private enum TranscriptHistoryStoreError: Error, LocalizedError {
    case couldNotQuarantineCorruptedFile(URL, String)

    var errorDescription: String? {
        switch self {
        case let .couldNotQuarantineCorruptedFile(url, reason):
            return "Die beschädigte History-Datei unter \(url.path) konnte nicht gesichert werden: \(reason)"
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
        do {
            return try JSONDecoder().decode([TranscriptHistoryEntry].self, from: data)
        } catch let decodingError {
            try quarantineCorruptedHistory(reason: "corrupt", originalError: decodingError)
            return []
        }
    }

    func retireLegacyHistory() throws {
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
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
