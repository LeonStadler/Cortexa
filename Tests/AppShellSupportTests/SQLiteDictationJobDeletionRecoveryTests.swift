import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class SQLiteDictationJobDeletionRecoveryTests: XCTestCase {
    func testFailedAudioRemovalLeavesRetryableJobAndPreservesUnrelatedData() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("deletion-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let targetJobID = UUID()
        let unrelatedJobID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        for jobID in [targetJobID, unrelatedJobID] {
            try repository.createJob(
                DictationJob(
                    id: jobID,
                    createdAt: timestamp,
                    updatedAt: timestamp,
                    state: .completed,
                    activeResultRevisionID: nil))
            try Data([1, 2, 3, 4]).write(
                to: audioDirectory.appendingPathComponent("\(jobID.uuidString).f32"))
        }

        let artifacts = FailOnceOnRemovalAudioArtifacts(
            base: AudioJournalArtifactStore(directoryURL: audioDirectory),
            failingJobID: targetJobID)
        let store = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL),
            audioArtifacts: artifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))

        XCTAssertThrowsError(try store.deleteHistoryJob(id: targetJobID))
        XCTAssertEqual(try repository.job(id: targetJobID).state, .deleting)
        XCTAssertTrue(artifacts.containsJournal(jobID: targetJobID))
        XCTAssertEqual(try repository.job(id: unrelatedJobID).state, .completed)
        XCTAssertTrue(artifacts.containsJournal(jobID: unrelatedJobID))

        XCTAssertEqual(try store.cleanupPendingJobDeletions(), [targetJobID])
        XCTAssertThrowsError(try repository.job(id: targetJobID))
        XCTAssertFalse(artifacts.containsJournal(jobID: targetJobID))
        XCTAssertEqual(try repository.job(id: unrelatedJobID).state, .completed)
        XCTAssertTrue(artifacts.containsJournal(jobID: unrelatedJobID))
        XCTAssertEqual(try store.cleanupPendingJobDeletions(), [])
    }
}

private final class FailOnceOnRemovalAudioArtifacts: AudioJournalArtifactAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private let base: AudioJournalArtifactStore
    private let failingJobID: UUID
    private var didFail = false

    init(base: AudioJournalArtifactStore, failingJobID: UUID) {
        self.base = base
        self.failingJobID = failingJobID
    }

    func ensureDirectory() throws { try base.ensureDirectory() }

    func audioJournalURL(jobID: UUID) -> URL { base.audioJournalURL(jobID: jobID) }

    func temporaryFinalizationWAVURL(jobID: UUID) -> URL {
        base.temporaryFinalizationWAVURL(jobID: jobID)
    }

    func containsJournal(jobID: UUID) -> Bool { base.containsJournal(jobID: jobID) }

    func hasConfirmedAudio(jobID: UUID, sampleCount: Int64) -> Bool {
        base.hasConfirmedAudio(jobID: jobID, sampleCount: sampleCount)
    }

    func acquireAudioJournalReadLease(jobID: UUID) -> AudioJournalReadLease {
        base.acquireAudioJournalReadLease(jobID: jobID)
    }

    func removeAudioJournal(jobID: UUID) throws {
        let shouldFail = locked { () -> Bool in
            guard jobID == failingJobID, !didFail else { return false }
            didFail = true
            return true
        }
        if shouldFail { throw DeletionRecoveryTestError.injectedAudioRemovalFailure }
        try base.removeAudioJournal(jobID: jobID)
    }

    func removeTemporaryFinalizationWAV(at url: URL) throws {
        try base.removeTemporaryFinalizationWAV(at: url)
    }

    func cleanupOrphanedAudioArtifacts(knownJobIDs: Set<UUID>) throws -> Int {
        try base.cleanupOrphanedAudioArtifacts(knownJobIDs: knownJobIDs)
    }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }
}

private enum DeletionRecoveryTestError: Error {
    case injectedAudioRemovalFailure
}
