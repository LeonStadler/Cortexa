import Foundation
import OSLog
import SnippetCore

@MainActor
protocol AuditLogging {
    var fileURL: URL { get }
    func append(_ line: String)
    func export(to destinationURL: URL) async throws
}

/// Each log has one serial writer. Exports enter the same queue after all accepted entries.
@MainActor
final class AuditLogger: AuditLogging {
    private nonisolated static let maxSizeBytes = 2 * 1024 * 1024
    private let queue = DispatchQueue(label: "cortexa.diagnostics.writer", qos: .utility)
    private let capacity = DispatchSemaphore(value: 512)
    private var dropped = 0
    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func append(_ line: String) {
        guard capacity.wait(timeout: .now()) == .success else {
            dropped += 1
            return
        }
        let prefix = dropped == 0 ? "" : "events_dropped=\(dropped) "
        dropped = 0
        let entry = DiagnosticPrivacy.safeLine(line)
        queue.async { [fileURL, capacity] in
            defer { capacity.signal() }
            do {
                let output = "[\(Date().ISO8601Format())] \(prefix)\(entry)\n"
                try Self.write(Data(output.utf8), to: fileURL)
            } catch {
                Logger(subsystem: "Cortexa", category: "diagnostics").error("audit.write.failed")
            }
        }
    }

    func export(to destinationURL: URL) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [fileURL] in
                continuation.resume(with: Result {
                    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
                    guard attributes[.type] as? FileAttributeType == .typeRegular,
                          fileURL.standardizedFileURL != destinationURL.standardizedFileURL else {
                        throw CocoaError(.fileReadNoPermission)
                    }
                    // Do not change permissions of a user-selected parent directory.
                    try Data(contentsOf: fileURL).write(to: destinationURL, options: .atomic)
                    try SecurePersistence.hardenFileIfPresent(at: destinationURL)
                })
            }
        }
    }

    private nonisolated static func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber else {
                throw CocoaError(.fileWriteNoPermission)
            }
            if size.intValue + data.count > maxSizeBytes {
                let backup = url.deletingPathExtension().appendingPathExtension("1.log")
                if manager.fileExists(atPath: backup.path) {
                    let type = try manager.attributesOfItem(atPath: backup.path)[.type] as? FileAttributeType
                    guard type == .typeRegular else { throw CocoaError(.fileWriteNoPermission) }
                    try manager.removeItem(at: backup)
                }
                try manager.moveItem(at: url, to: backup)
            }
        }
        guard manager.fileExists(atPath: url.path) else {
            try SecurePersistence.writeData(data, to: url)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
    }
}

enum DiagnosticPrivacy {
    static func safeLine(_ value: String) -> String {
        guard value.utf8.count <= 1024, !value.contains(where: \.isNewline) else {
            return "diagnostic.redacted"
        }
        let lower = value.lowercased()
        let sensitive = ["://", "/users/", "/private/", "/var/", "/tmp/", "~/", "path=",
                         "authorization", "bearer ", "sk-", "api_key", "apikey=", "token=",
                         "prompt=", "transcript=", "context=", "password="]
        return sensitive.contains(where: lower.contains) ? "diagnostic.redacted" : value
    }
}
