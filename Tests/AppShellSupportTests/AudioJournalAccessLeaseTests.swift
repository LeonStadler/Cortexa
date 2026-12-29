import AudioCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class AudioJournalAccessLeaseTests: XCTestCase {
    func testBatchDirectoryFailureReleasesReservationsForRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root)
        let store = AudioJournalArtifactStore(directoryURL: root)
        let ids = [UUID(), UUID()]
        let failures = store.removeAudioJournals(jobIDs: ids) { _ in true }
        XCTAssertEqual(Set(failures.keys), Set(ids))
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for id in ids { try Data([1]).write(to: store.audioJournalURL(jobID: id)) }
        XCTAssertTrue(store.removeAudioJournals(jobIDs: ids) { _ in true }.isEmpty)
        for id in ids { XCTAssertFalse(try store.containsJournal(jobID: id)) }
    }

    func testBatchRemovalOfManyJournals() throws {
        guard ProcessInfo.processInfo.environment["CORTEXA_RETENTION_SCALE_TEST"] == "1" else {
            throw XCTSkip("Set CORTEXA_RETENTION_SCALE_TEST=1 for the isolated file-system scale test.")
        }
        for count in [1_000, 5_000] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = AudioJournalArtifactStore(directoryURL: root)
            let ids = (0..<count).map { _ in UUID() }
            for id in ids {
                try Data([1]).write(to: store.audioJournalURL(jobID: id))
                try Data([1]).write(to: store.temporaryFinalizationWAVURL(jobID: id))
            }
            let started = ContinuousClock.now
            let failures = store.removeAudioJournals(jobIDs: ids) { _ in true }
            let duration = started.duration(to: .now)
            XCTAssertTrue(failures.isEmpty, "\(failures.count) artifacts could not be removed")
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            print("RETENTION_BATCH count=\(count) artifacts=\(count * 2) duration=\(duration)")
        }
    }

    func testBatchRemovalRespectsReadersAndRechecksRetention() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AudioJournalArtifactStore(directoryURL: root)
        let removable = UUID(), busy = UUID(), retained = UUID()
        var wavs: [UUID: URL] = [:]
        for id in [removable, busy, retained] {
            try Data([1]).write(to: store.audioJournalURL(jobID: id))
            let wav = store.temporaryFinalizationWAVURL(jobID: id)
            try Data([1]).write(to: wav)
            wavs[id] = wav
        }
        let reader = try store.acquireAudioJournalReadLease(jobID: busy)
        defer { reader.release() }
        var retainedChecks = 0
        let failures = store.removeAudioJournals(jobIDs: [removable, busy, retained]) { id in
            if id == retained { retainedChecks += 1; return retainedChecks == 1 }
            return true
        }
        XCTAssertEqual(failures[busy] as? AudioJournalArtifactStoreError, .journalInUse(jobID: busy, readers: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioJournalURL(jobID: removable).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(wavs[removable]).path))
        for id in [busy, retained] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioJournalURL(jobID: id).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(wavs[id]).path))
        }
    }

    func testOpenWriterPreventsJournalRemovalUntilRecordingFinishes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-journal-writer-lease-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let jobID = UUID()
        let sessionID = UUID()
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: root)
        let recordingStore = PCMJournalRecordingStore(
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.audio-journal-writer-lease",
                qos: .userInitiated))
        try recordingStore.start(
            jobID: jobID,
            attemptID: UUID(),
            sessionID: sessionID,
            journalURL: audioArtifacts.audioJournalURL(jobID: jobID),
            checkpointHandler: { _ in },
            failureHandler: { _, _, _ in XCTFail("Unexpected audio journal failure") },
            writerLease: try audioArtifacts.acquireAudioJournalWriteLease(jobID: jobID))

        XCTAssertThrowsError(try audioArtifacts.removeAudioJournal(jobID: jobID)) { error in
            XCTAssertEqual(
                error as? AudioJournalArtifactStoreError,
                .journalHasActiveWriter(jobID: jobID))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioArtifacts.audioJournalURL(jobID: jobID).path))

        try await recordingStore.finish()
        try audioArtifacts.removeAudioJournal(jobID: jobID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioArtifacts.audioJournalURL(jobID: jobID).path))
    }

    func testJournalMetadataAccessErrorsAreNotReportedAsMissingAudio() throws {
        let jobID = UUID()
        let expectedError = AudioJournalArtifactStoreError.metadataLookupFailed(
            jobID: jobID,
            code: EACCES)
        let artifactStore = AudioJournalArtifactStore(
            directoryURL: FileManager.default.temporaryDirectory,
            fileMetadataReader: { _, _ in throw expectedError })

        XCTAssertThrowsError(try artifactStore.containsJournal(jobID: jobID)) { error in
            XCTAssertEqual(error as? AudioJournalArtifactStoreError, expectedError)
        }
        XCTAssertThrowsError(try artifactStore.hasConfirmedAudio(jobID: jobID, sampleCount: 1)) { error in
            XCTAssertEqual(error as? AudioJournalArtifactStoreError, expectedError)
        }
    }

    func testNonRegularJournalIsReportedAsAnArtifactError() {
        let jobID = UUID()
        let artifactStore = AudioJournalArtifactStore(
            directoryURL: FileManager.default.temporaryDirectory,
            fileMetadataReader: { _, _ in
                AudioJournalFileMetadata(byteCount: 4096, isRegularFile: false)
            })

        XCTAssertThrowsError(try artifactStore.containsJournal(jobID: jobID)) { error in
            XCTAssertEqual(
                error as? AudioJournalArtifactStoreError,
                .journalIsNotRegularFile(jobID: jobID))
        }
        XCTAssertThrowsError(try artifactStore.hasConfirmedAudio(jobID: jobID, sampleCount: 1)) { error in
            XCTAssertEqual(
                error as? AudioJournalArtifactStoreError,
                .journalIsNotRegularFile(jobID: jobID))
        }
    }

    func testConcurrentReadLeasesDoNotBlockAndRemovalCanBeRetried() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-journal-concurrent-read-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let jobID = UUID()
        let audioURL = root.appendingPathComponent("\(jobID.uuidString).f32")
        try Data(repeating: 1, count: 4_000).write(to: audioURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: root)
        let firstLease = try audioArtifacts.acquireAudioJournalReadLease(jobID: jobID)
        let secondLeaseResult = RetentionResult()
        let secondLeaseFinished = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let secondLease = try audioArtifacts.acquireAudioJournalReadLease(jobID: jobID)
                secondLease.release()
            } catch {
                secondLeaseResult.setError(error)
            }
            secondLeaseFinished.signal()
        }

        XCTAssertEqual(secondLeaseFinished.wait(timeout: .now() + 2), .success)
        XCTAssertNil(secondLeaseResult.error)
        XCTAssertThrowsError(try audioArtifacts.removeAudioJournal(jobID: jobID)) { error in
            XCTAssertEqual(
                error as? AudioJournalArtifactStoreError,
                .journalInUse(jobID: jobID, readers: 1))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        firstLease.release()
        try audioArtifacts.removeAudioJournal(jobID: jobID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    func testRetentionReturnsPromptlyForAnActiveLeaseAndCanBeRetried() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-journal-lease-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let unrelatedJobID = UUID()
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(
                id: jobID,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                transcript: "completed transcript",
                languageCode: "de",
                mode: "finalize"),
            LegacyTranscriptRecord(
                id: unrelatedJobID,
                createdAt: Date(timeIntervalSince1970: 1_700_000_001),
                transcript: "another transcript",
                languageCode: "de",
                mode: "finalize")
        ])
        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        let unrelatedAudioURL = audioDirectory.appendingPathComponent("\(unrelatedJobID.uuidString).f32")
        try Data(repeating: 1, count: 4_000).write(to: audioURL)
        try Data(repeating: 1, count: 4_000).write(to: unrelatedAudioURL)

        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let coordinator = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.audio-journal-lease",
                qos: .userInitiated))
        let result = RetentionResult()
        let lease = try coordinator.acquireAudioJournalReadLease(jobID: jobID)
        let unrelatedRemovalFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try audioArtifacts.removeAudioJournal(jobID: unrelatedJobID)
            } catch {
                result.setError(error)
            }
            unrelatedRemovalFinished.signal()
        }
        XCTAssertEqual(unrelatedRemovalFinished.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unrelatedAudioURL.path))

        let retentionStarted = DispatchSemaphore(value: 0)
        let retentionFinished = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            retentionStarted.signal()
            do {
                try maintenanceStore.cleanupCompletedAudioJournals(policy: .immediately, now: Date())
            } catch {
                result.setError(error)
            }
            retentionFinished.signal()
        }

        XCTAssertEqual(retentionStarted.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(retentionFinished.wait(timeout: .now() + 2), .success)
        XCTAssertNotNil(result.error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        lease.release()
        try maintenanceStore.cleanupCompletedAudioJournals(policy: .immediately, now: Date())
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    private final class RetentionResult: @unchecked Sendable {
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
}
