import Darwin
import Foundation
import SnippetCore

struct AudioJournalFileMetadata: Equatable, Sendable {
    let byteCount: Int64
    let isRegularFile: Bool
}

enum AudioJournalArtifactStoreError: LocalizedError, Equatable {
    case metadataLookupFailed(jobID: UUID, code: Int32)
    case journalIsNotRegularFile(jobID: UUID)

    var errorDescription: String? {
        switch self {
        case let .metadataLookupFailed(jobID, code):
            let reason = String(cString: strerror(code))
            return "Das Audiojournal für Diktat \(jobID.uuidString) konnte nicht geprüft werden: \(reason) (errno \(code))."
        case let .journalIsNotRegularFile(jobID):
            return "Das Audiojournal für Diktat \(jobID.uuidString) ist keine reguläre Datei."
        }
    }
}

private final class AudioJournalAccessGate {
    let semaphore = DispatchSemaphore(value: 1)
    var users = 0
}

/// Owns paths, read leases, and deletion of durable audio files.
final class AudioJournalArtifactStore: @unchecked Sendable {
    typealias FileMetadataReader = (UUID, URL) throws -> AudioJournalFileMetadata?

    private let lock = NSLock()
    private var accessGates: [UUID: AudioJournalAccessGate] = [:]
    private let fileMetadataReader: FileMetadataReader
    let audioJournalDirectoryURL: URL

    convenience init(directoryURL: URL) {
        self.init(directoryURL: directoryURL, fileMetadataReader: Self.readFileMetadata)
    }

    init(directoryURL: URL, fileMetadataReader: @escaping FileMetadataReader) {
        self.audioJournalDirectoryURL = directoryURL
        self.fileMetadataReader = fileMetadataReader
    }

    func ensureDirectory() throws {
        try SecurePersistence.ensureDirectory(audioJournalDirectoryURL)
    }

    func audioJournalURL(jobID: UUID) -> URL {
        audioJournalDirectoryURL.appendingPathComponent("\(jobID.uuidString).f32", isDirectory: false)
    }

    func temporaryFinalizationWAVURL(jobID: UUID) -> URL {
        audioJournalDirectoryURL.appendingPathComponent(
            "\(jobID.uuidString)-\(UUID().uuidString).wav",
            isDirectory: false)
    }

    func containsJournal(jobID: UUID) throws -> Bool {
        guard let metadata = try fileMetadataReader(jobID, audioJournalURL(jobID: jobID)) else {
            return false
        }
        guard metadata.isRegularFile else {
            throw AudioJournalArtifactStoreError.journalIsNotRegularFile(jobID: jobID)
        }
        return true
    }

    func hasConfirmedAudio(jobID: UUID, sampleCount: Int64) throws -> Bool {
        let expectedByteCount = sampleCount.multipliedReportingOverflow(by: 4)
        guard !expectedByteCount.overflow, sampleCount > 0 else { return false }
        guard let metadata = try fileMetadataReader(jobID, audioJournalURL(jobID: jobID)) else {
            return false
        }
        guard metadata.isRegularFile else {
            throw AudioJournalArtifactStoreError.journalIsNotRegularFile(jobID: jobID)
        }
        return metadata.byteCount >= expectedByteCount.partialValue
    }

    func acquireAudioJournalReadLease(jobID: UUID) -> AudioJournalReadLease {
        let gate = withLock { () -> AudioJournalAccessGate in
            let gate = accessGates[jobID] ?? AudioJournalAccessGate()
            gate.users += 1
            accessGates[jobID] = gate
            return gate
        }
        gate.semaphore.wait()
        return AudioJournalReadLease { [weak self] in
            gate.semaphore.signal()
            self?.release(gate, jobID: jobID)
        }
    }

    func removeAudioJournal(jobID: UUID) throws {
        let lease = acquireAudioJournalReadLease(jobID: jobID)
        defer { lease.release() }
        do {
            try FileManager.default.removeItem(at: audioJournalURL(jobID: jobID))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Repeated deletion is safe when startup cleanup already removed the artifact.
        }
    }

    func removeTemporaryFinalizationWAV(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Startup cleanup may already have removed this temporary artifact.
        }
    }

    func cleanupOrphanedAudioArtifacts(knownJobIDs: Set<UUID>) throws -> Int {
        guard FileManager.default.fileExists(atPath: audioJournalDirectoryURL.path) else { return 0 }
        let files = try FileManager.default.contentsOfDirectory(
            at: audioJournalDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        var removedCount = 0

        for fileURL in files {
            switch fileURL.pathExtension.lowercased() {
            case "f32":
                let fileName = fileURL.deletingPathExtension().lastPathComponent
                guard let jobID = UUID(uuidString: fileName), !knownJobIDs.contains(jobID) else { continue }
                try FileManager.default.removeItem(at: fileURL)
                removedCount += 1
            case "wav":
                let fileName = fileURL.deletingPathExtension().lastPathComponent
                guard Self.isTemporaryFinalizationWAV(fileName) else { continue }
                try FileManager.default.removeItem(at: fileURL)
                removedCount += 1
            default:
                continue
            }
        }
        return removedCount
    }

    private func release(_ gate: AudioJournalAccessGate, jobID: UUID) {
        withLock {
            guard accessGates[jobID] === gate else { return }
            gate.users -= 1
            if gate.users == 0 { accessGates.removeValue(forKey: jobID) }
        }
    }

    private func withLock<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }

    private static func readFileMetadata(
        jobID: UUID,
        fileURL: URL
    ) throws -> AudioJournalFileMetadata? {
        var fileStatus = Darwin.stat()
        let result = fileURL.path.withCString { path in
            Darwin.lstat(path, &fileStatus)
        }
        guard result == 0 else {
            let code = errno
            guard code == ENOENT else {
                throw AudioJournalArtifactStoreError.metadataLookupFailed(jobID: jobID, code: code)
            }
            return nil
        }

        return AudioJournalFileMetadata(
            byteCount: Int64(fileStatus.st_size),
            isRegularFile: (fileStatus.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG))
    }

    private static func isTemporaryFinalizationWAV(_ fileName: String) -> Bool {
        let jobIDEnd = fileName.index(fileName.startIndex, offsetBy: min(36, fileName.count))
        guard fileName.distance(from: fileName.startIndex, to: jobIDEnd) == 36,
              UUID(uuidString: String(fileName[..<jobIDEnd])) != nil
        else { return false }
        let suffix = fileName[jobIDEnd...]
        guard suffix.first == "-" else { return false }
        return UUID(uuidString: String(suffix.dropFirst())) != nil
    }
}
