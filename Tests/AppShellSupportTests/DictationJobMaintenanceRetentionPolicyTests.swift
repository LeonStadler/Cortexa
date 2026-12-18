import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class DictationJobMaintenanceRetentionPolicyTests: XCTestCase {
    func testRecoveryPaginationSkipsInvisibleCompletedJobs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let now = Date()
        let visibleID = UUID()
        let seedID = UUID()
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(id: seedID, createdAt: now, transcript: "seed", languageCode: "de", mode: "finalize")
        ])
        let configuration = try XCTUnwrap(repository.listJobs(limit: 1).first.flatMap {
            try repository.listAttempts(jobID: $0.id).first
        }).configuration
        try repository.beginJobDeletion(id: seedID, updatedAt: now)
        try repository.deleteJob(id: seedID)
        var visibleIDs = [visibleID]
        for index in 0...105 {
            let id = index == 0 ? visibleID : UUID()
            let date = now.addingTimeInterval(Double(index + 1))
            let state: DictationJobState = index == 0 ? .interrupted : .completed
            try repository.createJobAndAttempt(
                job: DictationJob(id: id, createdAt: date, updatedAt: date, state: state, activeResultRevisionID: nil),
                attempt: DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .finalize,
                    state: index == 0 ? .interrupted : .succeeded, configuration: configuration,
                    createdAt: date, updatedAt: date, checkpointStage: nil, checkpointOffset: 0, failureMessage: nil))
        }
        for index in 0..<3 {
            let id = UUID()
            visibleIDs.append(id)
            let date = now.addingTimeInterval(Double(200 + index))
            try repository.createJobAndAttempt(
                job: DictationJob(id: id, createdAt: date, updatedAt: date, state: .interrupted, activeResultRevisionID: nil),
                attempt: DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .finalize,
                    state: .interrupted, configuration: configuration, createdAt: date, updatedAt: date,
                    checkpointStage: nil, checkpointOffset: 0, failureMessage: nil))
        }
        let store = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: SQLiteDictationJobRepositoryProvider(databaseURL: url),
            audioArtifacts: AudioJournalArtifactStore(directoryURL: root.appendingPathComponent("audio")),
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let first = try store.recoveryPage(limit: 2, offset: 0).map(\.id)
        let second = try store.recoveryPage(limit: 2, offset: 2).map(\.id)
        XCTAssertEqual(first + second, Array(visibleIDs.reversed()))
        XCTAssertTrue(try store.recoveryPage(limit: 2, offset: 4).isEmpty)
    }

    func testCleanupReportsCompletedJobMissingActiveResultAndPreservesAudio() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("retention-missing-active-result-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let completedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try repository.createJob(
            DictationJob(
                id: jobID,
                createdAt: completedAt,
                updatedAt: completedAt,
                state: .completed,
                activeResultRevisionID: nil))
        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        try Data([1, 2, 3, 4]).write(to: audioURL)
        let store = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL),
            audioArtifacts: AudioJournalArtifactStore(directoryURL: audioDirectory),
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))

        XCTAssertThrowsError(try store.cleanupCompletedAudioJournals(policy: .immediately, now: completedAt)) { error in
            guard let runtimeError = error as? DictationRuntimeError,
                  case let .audioRetentionCleanupFailed(failures) = runtimeError else {
                XCTFail("Expected a typed retention failure, got \(error)")
                return
            }
            XCTAssertEqual(failures, ["\(jobID.uuidString): abgeschlossener Job ohne aktive Ergebnisversion"])
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))
    }

    func testPolicyExtensionDuringRemovalAppliesBeforeNextJournal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("retention-policy-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let newerJobID = UUID()
        let olderJobID = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldCompletionDate = now.addingTimeInterval(-8 * 24 * 60 * 60)
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(
                id: newerJobID,
                createdAt: oldCompletionDate.addingTimeInterval(1),
                transcript: "newer completed dictation",
                languageCode: "en",
                mode: "finalize"),
            LegacyTranscriptRecord(
                id: olderJobID,
                createdAt: oldCompletionDate,
                transcript: "older completed dictation",
                languageCode: "en",
                mode: "finalize")
        ])

        for jobID in [newerJobID, olderJobID] {
            try Data([1, 2, 3, 4]).write(
                to: audioDirectory.appendingPathComponent("\(jobID.uuidString).f32"),
                options: [.atomic])
        }

        let blockingArtifacts = BlockingAudioJournalArtifacts(
            base: AudioJournalArtifactStore(directoryURL: audioDirectory),
            blockedJobID: newerJobID)
        let store = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL),
            audioArtifacts: blockingArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        store.setAudioRetentionPolicy(.immediately)

        let cleanupFinished = DispatchSemaphore(value: 0)
        let cleanupResult = RetentionCleanupResult()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try store.cleanupCompletedAudioJournals(policy: .immediately, now: now)
            } catch {
                cleanupResult.setError(error)
            }
            cleanupFinished.signal()
        }

        let firstRemovalStarted = blockingArtifacts.firstRemovalStarted.wait(timeout: .now() + 2)
        XCTAssertEqual(firstRemovalStarted, .success)

        let policyUpdateFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            store.setAudioRetentionPolicy(.forever)
            policyUpdateFinished.signal()
        }
        let policyUpdateResult = policyUpdateFinished.wait(timeout: .now() + 2)
        blockingArtifacts.releaseFirstRemoval.signal()

        XCTAssertEqual(policyUpdateResult, .success)
        XCTAssertEqual(cleanupFinished.wait(timeout: .now() + 2), .success)
        XCTAssertNil(cleanupResult.error)
        XCTAssertFalse(fileExists(jobID: newerJobID, in: audioDirectory))
        XCTAssertTrue(fileExists(jobID: olderJobID, in: audioDirectory))
    }

    private func fileExists(jobID: UUID, in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(jobID.uuidString).f32").path)
    }
}

private final class BlockingAudioJournalArtifacts: AudioJournalArtifactAccessing, @unchecked Sendable {
    private let base: AudioJournalArtifactStore
    private let blockedJobID: UUID
    let firstRemovalStarted = DispatchSemaphore(value: 0)
    let releaseFirstRemoval = DispatchSemaphore(value: 0)

    init(base: AudioJournalArtifactStore, blockedJobID: UUID) {
        self.base = base
        self.blockedJobID = blockedJobID
    }

    func ensureDirectory() throws { try base.ensureDirectory() }

    func audioJournalURL(jobID: UUID) -> URL { base.audioJournalURL(jobID: jobID) }

    func temporaryFinalizationWAVURL(jobID: UUID) -> URL {
        base.temporaryFinalizationWAVURL(jobID: jobID)
    }

    func containsJournal(jobID: UUID) throws -> Bool { try base.containsJournal(jobID: jobID) }

    func hasConfirmedAudio(jobID: UUID, sampleCount: Int64) throws -> Bool {
        try base.hasConfirmedAudio(jobID: jobID, sampleCount: sampleCount)
    }

    func acquireAudioJournalReadLease(jobID: UUID) throws -> AudioJournalReadLease {
        try base.acquireAudioJournalReadLease(jobID: jobID)
    }

    func acquireAudioJournalWriteLease(jobID: UUID) throws -> AudioJournalWriteLease {
        try base.acquireAudioJournalWriteLease(jobID: jobID)
    }

    func removeAudioJournal(jobID: UUID) throws {
        if jobID == blockedJobID {
            firstRemovalStarted.signal()
            _ = releaseFirstRemoval.wait(timeout: .now() + 5)
        }
        try base.removeAudioJournal(jobID: jobID)
    }

    func removeTemporaryFinalizationWAV(at url: URL) throws {
        try base.removeTemporaryFinalizationWAV(at: url)
    }

    func cleanupOrphanedAudioArtifacts(knownJobIDs: Set<UUID>) throws -> Int {
        try base.cleanupOrphanedAudioArtifacts(knownJobIDs: knownJobIDs)
    }
}

private final class RetentionCleanupResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedError: Error?

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    func setError(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        storedError = error
    }
}
