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
    case journalInUse(jobID: UUID, readers: Int)
    case journalHasActiveWriter(jobID: UUID)
    case journalIsBeingRemoved(jobID: UUID)

    var errorDescription: String? {
        switch self {
        case let .metadataLookupFailed(jobID, code):
            let reason = String(cString: strerror(code))
            return "Das Audiojournal für Diktat \(jobID.uuidString) konnte nicht geprüft werden: \(reason) (errno \(code))."
        case let .journalIsNotRegularFile(jobID):
            return "Das Audiojournal für Diktat \(jobID.uuidString) ist keine reguläre Datei."
        case let .journalInUse(jobID, readers):
            return "Das Audiojournal für Diktat \(jobID.uuidString) wird gerade von \(readers) aktiven Lesevorgängen verwendet. Die Löschung kann nach Abschluss erneut versucht werden."
        case let .journalHasActiveWriter(jobID):
            return "Das Audiojournal für Diktat \(jobID.uuidString) wird noch beschrieben. Die Löschung kann nach Abschluss der Aufnahme erneut versucht werden."
        case let .journalIsBeingRemoved(jobID):
            return "Das Audiojournal für Diktat \(jobID.uuidString) wird gerade gelöscht. Bitte den Zugriff erneut versuchen."
        }
    }
}

private struct AudioJournalAccessState {
    var readerCount = 0
    var writerCount = 0
    var isDeleting = false
}

/// Owns paths, read leases, and deletion of durable audio files.
final class AudioJournalArtifactStore: @unchecked Sendable {
    typealias FileMetadataReader = (UUID, URL) throws -> AudioJournalFileMetadata?

    private let lock = NSLock()
    private var accessStates: [UUID: AudioJournalAccessState] = [:]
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

    func acquireAudioJournalReadLease(jobID: UUID) throws -> AudioJournalReadLease {
        try withLock {
            var state = accessStates[jobID] ?? AudioJournalAccessState()
            guard !state.isDeleting else {
                throw AudioJournalArtifactStoreError.journalIsBeingRemoved(jobID: jobID)
            }
            state.readerCount += 1
            accessStates[jobID] = state
        }
        return AudioJournalReadLease { [weak self] in
            self?.releaseReadLease(jobID: jobID)
        }
    }

    func acquireAudioJournalWriteLease(jobID: UUID) throws -> AudioJournalWriteLease {
        try withLock {
            var state = accessStates[jobID] ?? AudioJournalAccessState()
            guard !state.isDeleting else {
                throw AudioJournalArtifactStoreError.journalIsBeingRemoved(jobID: jobID)
            }
            state.writerCount += 1
            accessStates[jobID] = state
        }
        return AudioJournalWriteLease { [weak self] in
            self?.releaseWriteLease(jobID: jobID)
        }
    }

    func removeAudioJournal(jobID: UUID) throws {
        try reserveDeletion(jobID: jobID)
        defer { finishDeletion(jobID: jobID) }
        let files = try temporaryWAVsByJob()
        try removeReservedAudio(jobID: jobID, temporaryWAVs: files[jobID] ?? [])
    }

    func removeAudioJournals(jobIDs: [UUID], shouldRemove: (UUID) -> Bool) -> [UUID: Error] {
        var failures: [UUID: Error] = [:]
        var reserved: [UUID] = []
        var seen: Set<UUID> = []
        for id in jobIDs where seen.insert(id).inserted && shouldRemove(id) {
            do {
                try reserveDeletion(jobID: id)
                reserved.append(id)
            } catch { failures[id] = error }
        }
        defer { reserved.forEach { finishDeletion(jobID: $0) } }
        guard !reserved.isEmpty else { return failures }
        let files: [UUID: [URL]]
        do { files = try temporaryWAVsByJob() }
        catch {
            for id in reserved { failures[id] = error }
            return failures
        }
        for id in reserved where shouldRemove(id) {
            do { try removeReservedAudio(jobID: id, temporaryWAVs: files[id] ?? []) }
            catch { failures[id] = error }
        }
        return failures
    }

    private func reserveDeletion(jobID: UUID) throws {
        try withLock {
            var state = accessStates[jobID] ?? AudioJournalAccessState()
            guard !state.isDeleting else {
                throw AudioJournalArtifactStoreError.journalIsBeingRemoved(jobID: jobID)
            }
            guard state.readerCount == 0 else {
                throw AudioJournalArtifactStoreError.journalInUse(
                    jobID: jobID,
                    readers: state.readerCount)
            }
            guard state.writerCount == 0 else {
                throw AudioJournalArtifactStoreError.journalHasActiveWriter(jobID: jobID)
            }
            state.isDeleting = true
            accessStates[jobID] = state
        }
    }

    private func temporaryWAVsByJob() throws -> [UUID: [URL]] {
        var files: [UUID: [URL]] = [:]
        if FileManager.default.fileExists(atPath: audioJournalDirectoryURL.path) {
            let entries = try FileManager.default.contentsOfDirectory(
                at: audioJournalDirectoryURL, includingPropertiesForKeys: nil)
            for entry in entries where entry.pathExtension.lowercased() == "wav" {
                let name = entry.deletingPathExtension().lastPathComponent
                guard Self.isTemporaryFinalizationWAV(name),
                      let id = UUID(uuidString: String(name.prefix(36))) else { continue }
                files[id, default: []].append(entry)
            }
        }
        return files
    }

    private func removeReservedAudio(jobID: UUID, temporaryWAVs: [URL]) throws {
        for entry in temporaryWAVs {
            do { try FileManager.default.removeItem(at: entry) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {
                // A concurrent finalization cleanup has already removed it.
            }
        }
        do {
            try FileManager.default.removeItem(at: audioJournalURL(jobID: jobID))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Repeated deletion is safe when startup cleanup already removed the artifact.
        }
    }

    func removeTemporaryFinalizationWAV(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            let failure = error as NSError
            if failure.domain == NSCocoaErrorDomain,
               (failure.code == CocoaError.fileNoSuchFile.rawValue || failure.code == CocoaError.fileReadNoSuchFile.rawValue) {
                // Startup cleanup may already have removed this temporary artifact.
                return
            }
            throw error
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

    private func releaseReadLease(jobID: UUID) {
        withLock {
            guard var state = accessStates[jobID], state.readerCount > 0 else { return }
            state.readerCount -= 1
            update(state, for: jobID)
        }
    }

    private func releaseWriteLease(jobID: UUID) {
        withLock {
            guard var state = accessStates[jobID], state.writerCount > 0 else { return }
            state.writerCount -= 1
            update(state, for: jobID)
        }
    }

    private func finishDeletion(jobID: UUID) {
        withLock {
            guard var state = accessStates[jobID] else { return }
            state.isDeleting = false
            update(state, for: jobID)
        }
    }

    private func update(_ state: AudioJournalAccessState, for jobID: UUID) {
        if state.readerCount == 0, state.writerCount == 0, !state.isDeleting {
            accessStates.removeValue(forKey: jobID)
        } else {
            accessStates[jobID] = state
        }
    }

    private func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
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
