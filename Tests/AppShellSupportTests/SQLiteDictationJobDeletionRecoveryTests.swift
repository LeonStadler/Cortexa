import AudioCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class SQLiteDictationJobDeletionRecoveryTests: XCTestCase {
    func testDiscardingActiveJobKeepsDeletionRetryableAfterAudioRemovalFailure() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("active-deletion-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let provider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let artifacts = FailOnceOnRemovalAudioArtifacts(
            base: AudioJournalArtifactStore(directoryURL: audioDirectory),
            failingJobID: nil)
        let store = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: provider,
            audioArtifacts: artifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let coordinator = DurableDictationJobCoordinator(
            repositoryProvider: provider,
            maintenanceStore: store,
            audioJournalArtifactStore: artifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "test.active-job-deletion",
                qos: .userInitiated))

        let sessionID = UUID()
        let jobID = try coordinator.begin(
            configuration: makeConfigurationSnapshot(),
            runtimeMode: .streaming,
            sessionID: sessionID,
            onFailure: { _, _, _ in })
        artifacts.failNextRemoval(for: jobID)
        try await coordinator.finishAudioJournal()

        var reportedFailure: Error?
        try coordinator.discardActiveJob(sessionID: sessionID) { error in
            reportedFailure = error
        }

        let repository = try provider.openRepository()
        XCTAssertNotNil(reportedFailure)
        XCTAssertNil(coordinator.activeJobIdentity)
        XCTAssertEqual(try repository.job(id: jobID).state, .deleting)
        XCTAssertTrue(try artifacts.containsJournal(jobID: jobID))

        XCTAssertEqual(try store.cleanupPendingJobDeletions(), [jobID])
        XCTAssertThrowsError(try repository.job(id: jobID))
        XCTAssertFalse(try artifacts.containsJournal(jobID: jobID))
    }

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
        XCTAssertTrue(try artifacts.containsJournal(jobID: targetJobID))
        XCTAssertEqual(try repository.job(id: unrelatedJobID).state, .completed)
        XCTAssertTrue(try artifacts.containsJournal(jobID: unrelatedJobID))

        XCTAssertEqual(try store.cleanupPendingJobDeletions(), [targetJobID])
        XCTAssertThrowsError(try repository.job(id: targetJobID))
        XCTAssertFalse(try artifacts.containsJournal(jobID: targetJobID))
        XCTAssertEqual(try repository.job(id: unrelatedJobID).state, .completed)
        XCTAssertTrue(try artifacts.containsJournal(jobID: unrelatedJobID))
        XCTAssertEqual(try store.cleanupPendingJobDeletions(), [])
    }

    private func makeConfigurationSnapshot() -> DictationConfigurationSnapshot {
        DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1,
            pipelineVersion: 1,
            modelProviderID: "local",
            modelID: "whisper-small",
            modelRevision: nil,
            languageCode: "en",
            translationEnabled: false,
            preprocessingVersion: 1,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: "quality",
                effectiveThreadCount: 4,
                effectiveBeamSize: 1,
                effectiveChunkMilliseconds: 500,
                maximumRecordingDurationSeconds: nil),
            aiProviderID: nil,
            aiModelID: nil,
            snippetRules: [],
            dictionaryTerms: [],
            aiOptions: SnapshotAIOptions(
                enabled: false,
                applyDuringLiveInsertion: false,
                applyToFinalResult: false,
                revisionGoal: "cleanup",
                formattingMode: "asSpoken",
                writingStyle: "none",
                salutation: "none",
                cleanupEnabled: false,
                cleanupIntensity: 0,
                toneAdjustmentEnabled: false,
                salutationAdjustmentEnabled: false,
                formatAdaptationEnabled: false),
            asrPrompt: nil)
    }
}

private final class FailOnceOnRemovalAudioArtifacts: AudioJournalArtifactAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private let base: AudioJournalArtifactStore
    private var failingJobID: UUID?
    private var didFail = false

    init(base: AudioJournalArtifactStore, failingJobID: UUID?) {
        self.base = base
        self.failingJobID = failingJobID
    }

    func failNextRemoval(for jobID: UUID) {
        locked {
            failingJobID = jobID
            didFail = false
        }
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
