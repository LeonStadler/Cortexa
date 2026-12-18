import AudioCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class SQLiteDictationJobDeletionRecoveryTests: XCTestCase {
    func testLateReprocessingFailureCannotUndoDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let id = UUID(), attemptID = UUID(), now = Date()
        try repository.createJobAndAttempt(
            job: DictationJob(id: id, createdAt: now, updatedAt: now, state: .processing, activeResultRevisionID: nil),
            attempt: DictationProcessingAttempt(id: attemptID, jobID: id, pipeline: .reprocess, state: .running,
                configuration: makeConfigurationSnapshot(), createdAt: now, updatedAt: now,
                checkpointStage: nil, checkpointOffset: 0, failureMessage: nil))
        let artifacts = AudioJournalArtifactStore(directoryURL: root.appendingPathComponent("audio"))
        try artifacts.ensureDirectory()
        let journal = artifacts.audioJournalURL(jobID: id)
        try Data([0, 0, 0, 0]).write(to: journal)
        let provider = SQLiteDictationJobRepositoryProvider(databaseURL: url)
        let maintenance = SQLiteDictationJobMaintenanceStore(repositoryProvider: provider,
            audioArtifacts: artifacts, historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let store = DurableDictationJobCoordinator(repositoryProvider: provider, maintenanceStore: maintenance,
            audioJournalArtifactStore: artifacts, audioProcessingQueue: AudioProcessingQueue(label: "test.delete", qos: .userInitiated))
        let original = try repository.job(id: id)
        try repository.beginJobDeletion(id: id, updatedAt: now)
        XCTAssertThrowsError(try store.recordReprocessingFailure(job: original, attemptID: attemptID,
            wasCancelled: false, failureMessage: "late", updatedAt: now)) {
            XCTAssertEqual($0 as? JobPersistenceError, .jobIsDeleting(id: id))
        }
        XCTAssertEqual(try repository.job(id: id).state, .deleting)
        XCTAssertEqual(try maintenance.cleanupPendingJobDeletions(), [id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testSQLiteCheckpointOnFullVolumePreservesLastCommittedOffset() async throws {
        guard let path = ProcessInfo.processInfo.environment["CORTEXA_FULL_VOLUME_TEST_ROOT"] else {
            throw XCTSkip("Requires an isolated, size-limited test volume.")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let size = try FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemSize] as? NSNumber
        guard path.hasPrefix("/private/tmp/cortexa-full-volume-"), !path.contains("/../"),
              FileManager.default.fileExists(atPath: root.appendingPathComponent(".cortexa-test-volume").path),
              let size, size.int64Value <= 64 * 1_024 * 1_024 else {
            XCTFail("The full-volume test requires a marked temporary volume of at most 64 MiB.")
            return
        }
        let databaseURL = root.appendingPathComponent("jobs.sqlite")
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let id = UUID(), attemptID = UUID(), now = Date()
        let attempt = DictationProcessingAttempt(id: attemptID, jobID: id, pipeline: .finalize,
            state: .running, configuration: makeConfigurationSnapshot(), createdAt: now, updatedAt: now,
            checkpointStage: DictationProcessingCheckpointStage.audio.rawValue, checkpointOffset: 0,
            failureMessage: nil)
        try repository.createJobAndAttempt(job: DictationJob(id: id, createdAt: now, updatedAt: now,
            state: .capturing, activeResultRevisionID: nil), attempt: attempt)
        try repository.updateAudioCheckpoint(attemptID: attemptID, sampleOffset: 4_000, updatedAt: now)
        let filler = root.appendingPathComponent("sqlite-filler.bin")
        XCTAssertTrue(FileManager.default.createFile(atPath: filler.path, contents: nil))
        let handle = try FileHandle(forWritingTo: filler)
        var full = false
        for _ in 0..<128 {
            do { try handle.write(contentsOf: Data(repeating: 0x5a, count: 1_048_576)) }
            catch { full = true; break }
        }
        if full {
            for blockSize in [65_536, 4_096, 512] {
                for _ in 0..<512 {
                    do { try handle.write(contentsOf: Data(repeating: 0x5a, count: blockSize)) }
                    catch { break }
                }
            }
        }
        try? handle.close()
        guard full else { XCTFail("The isolated volume did not fill within the safety limit."); return }
        var lastCommitted: Int64 = 4_000
        var failure: Error?
        for offset in stride(from: Int64(8_000), through: 520_000, by: 4_000) {
            do {
                try repository.updateAudioCheckpoint(attemptID: attemptID, sampleOffset: offset, updatedAt: Date())
                lastCommitted = offset
            } catch { failure = error; break }
        }
        XCTAssertNotNil(failure, "A full volume must eventually reject a checkpoint.")
        let audioDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: audioDirectory) }
        let journal = audioDirectory.appendingPathComponent("journal.f32")
        try Data(count: Int(lastCommitted) * MemoryLayout<Float>.size).write(to: journal)
        let failedCheckpoint = expectation(description: "journal reports the SQLite checkpoint failure")
        let writer = try PCMJournalWriter(fileURL: journal, confirmedSampleOffset: lastCommitted,
            maximumPendingSamples: 4_000,
            checkpointHandler: { checkpoint in
                try repository.updateAudioCheckpoint(attemptID: attemptID,
                    sampleOffset: checkpoint.sampleOffset, updatedAt: Date())
            }, failureHandler: { error in
                guard case .checkpointPersistenceFailed = error else {
                    XCTFail("Expected a checkpoint failure, got \(error)")
                    return
                }
                failedCheckpoint.fulfill()
            })
        try writer.enqueue(samples: [Float](repeating: 0.25, count: 4_000))
        await fulfillment(of: [failedCheckpoint], timeout: 5)
        do { try await writer.finish(); XCTFail("The failed checkpoint must be reported on finish.") } catch { }
        XCTAssertEqual(try Data(contentsOf: journal).count, Int(lastCommitted + 4_000) * MemoryLayout<Float>.size)
        try FileManager.default.removeItem(at: filler)
        let reopened = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        XCTAssertEqual(try reopened.attempt(id: attemptID).checkpointOffset, lastCommitted)
    }

    func testPendingDeletionBatchKeepsBusyJobAndFinishesOthers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let provider = SQLiteDictationJobRepositoryProvider(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        let repository = try provider.openRepository()
        let artifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let busy = UUID(), removable = UUID()
        let timestamp = Date()
        for id in [busy, removable] {
            try repository.createJob(DictationJob(id: id, createdAt: timestamp, updatedAt: timestamp,
                state: .completed, activeResultRevisionID: nil))
            try repository.beginJobDeletion(id: id, updatedAt: timestamp)
            try Data([1]).write(to: artifacts.audioJournalURL(jobID: id))
        }
        let reader = try artifacts.acquireAudioJournalReadLease(jobID: busy)
        let store = SQLiteDictationJobMaintenanceStore(repositoryProvider: provider, audioArtifacts: artifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        XCTAssertThrowsError(try store.cleanupPendingJobDeletions())
        XCTAssertEqual(try repository.job(id: busy).state, .deleting)
        XCTAssertTrue(try artifacts.containsJournal(jobID: busy))
        XCTAssertThrowsError(try repository.job(id: removable))
        XCTAssertFalse(try artifacts.containsJournal(jobID: removable))
        reader.release()
        XCTAssertEqual(try store.cleanupPendingJobDeletions(), [busy])
        XCTAssertThrowsError(try repository.job(id: busy))
    }

    func testProcessDeathDuringDeletionIsRecoveredIdempotently() throws {
        for boundary in ["after-marker", "after-audio-removal"] {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("deletion-crash-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
            let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
            try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

            let targetJobID = UUID()
            let unrelatedJobID = UUID()
            let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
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
            let targetWAV = audioDirectory.appendingPathComponent("\(targetJobID.uuidString)-\(UUID().uuidString).wav")
            let unrelatedWAV = audioDirectory.appendingPathComponent("\(unrelatedJobID.uuidString)-\(UUID().uuidString).wav")
            let foreignWAV = audioDirectory.appendingPathComponent("\(targetJobID.uuidString)-not-a-uuid.wav")
            for url in [targetWAV, unrelatedWAV, foreignWAV] {
                try Data([1, 2, 3, 4]).write(to: url)
            }

            let process = Process()
            process.executableURL = try xctestExecutableURL()
            process.arguments = [
                "-XCTest",
                "AppShellSupportTests.SQLiteDictationJobDeletionRecoveryTests/testDeletionCrashChild",
                Bundle(for: SQLiteDictationJobDeletionRecoveryTests.self).bundleURL.path
            ]
            var environment = ProcessInfo.processInfo.environment
            let sanitizer = Bundle(for: SQLiteDictationJobDeletionRecoveryTests.self).bundleURL
                .appendingPathComponent("Contents/Frameworks/libclang_rt.tsan_osx_dynamic.dylib")
            if FileManager.default.fileExists(atPath: sanitizer.path) {
                let existing = environment["DYLD_INSERT_LIBRARIES"].map { ":" + $0 } ?? ""
                environment["DYLD_INSERT_LIBRARIES"] = sanitizer.path + existing
            }
            environment["CORTEXA_TEST_DELETION_CRASH_ROOT"] = root.path
            environment["CORTEXA_TEST_DELETION_CRASH_JOB"] = targetJobID.uuidString
            environment["CORTEXA_TEST_DELETION_CRASH_BOUNDARY"] = boundary
            process.environment = environment
            let nullOutput = try FileHandle(forWritingTo: URL(fileURLWithPath: "/dev/null"))
            defer { try? nullOutput.close() }
            process.standardOutput = nullOutput
            process.standardError = nullOutput
            try process.run()
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            process.waitUntilExit()
            timeout.cancel()

            XCTAssertEqual(process.terminationReason, .uncaughtSignal, "Boundary: \(boundary)")
            XCTAssertEqual(process.terminationStatus, SIGKILL, "Boundary: \(boundary)")
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: root.appendingPathComponent("deletion-crash-ready").path),
                "The child must reach the requested deletion boundary before termination.")

            let targetAudioURL = audioDirectory.appendingPathComponent("\(targetJobID.uuidString).f32")
            if boundary == "after-marker" {
                XCTAssertTrue(FileManager.default.fileExists(atPath: targetAudioURL.path))
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: targetAudioURL.path))
            }

            let reopenedProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
            let reopenedRepository = try reopenedProvider.openRepository()
            XCTAssertEqual(try reopenedRepository.job(id: targetJobID).state, .deleting)

            let artifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
            let store = SQLiteDictationJobMaintenanceStore(
                repositoryProvider: reopenedProvider,
                audioArtifacts: artifacts,
                historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
            XCTAssertEqual(try store.cleanupPendingJobDeletions(), [targetJobID])
            XCTAssertThrowsError(try reopenedRepository.job(id: targetJobID))
            XCTAssertFalse(try artifacts.containsJournal(jobID: targetJobID))
            XCTAssertFalse(FileManager.default.fileExists(atPath: targetWAV.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedWAV.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: foreignWAV.path))
            XCTAssertEqual(try reopenedRepository.job(id: unrelatedJobID).state, .completed)
            XCTAssertTrue(try artifacts.containsJournal(jobID: unrelatedJobID))
            XCTAssertEqual(try store.cleanupPendingJobDeletions(), [])
        }
    }

    private func xctestExecutableURL() throws -> URL {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", "xctest"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else {
            throw NSError(domain: "CortexaTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "xctest executable could not be located."])
        }
        return URL(fileURLWithPath: path)
    }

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

    func testDeletionCrashChild() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rootPath = environment["CORTEXA_TEST_DELETION_CRASH_ROOT"],
              let jobID = environment["CORTEXA_TEST_DELETION_CRASH_JOB"].flatMap(UUID.init(uuidString:)),
              let boundary = environment["CORTEXA_TEST_DELETION_CRASH_BOUNDARY"]
        else { return }

        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        try repository.beginJobDeletion(id: jobID, updatedAt: Date())
        if boundary == "after-audio-removal" {
            try AudioJournalArtifactStore(
                directoryURL: AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root))
                .removeAudioJournal(jobID: jobID)
        }

        try Data("ready".utf8).write(
            to: root.appendingPathComponent("deletion-crash-ready"),
            options: .atomic)
        kill(getpid(), SIGKILL)
        XCTFail("The child should be terminated after the requested deletion boundary.")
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

    func acquireAudioJournalWriteLease(jobID: UUID) throws -> AudioJournalWriteLease {
        try base.acquireAudioJournalWriteLease(jobID: jobID)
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
