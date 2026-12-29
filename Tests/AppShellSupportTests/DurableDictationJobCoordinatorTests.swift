import AudioCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class DurableDictationJobCoordinatorTests: XCTestCase {
    func testConcurrentBeginIsRejectedBeforeFirstRepositoryOpenCompletes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = SQLiteDictationJobRepositoryProvider(databaseURL: root.appendingPathComponent("jobs.sqlite"))
        let entered = expectation(description: "first start reserved before repository open")
        entered.assertForOverFulfill = false
        let gate = DispatchSemaphore(value: 0)
        let provider = BlockingRepositoryProvider(base: base, gate: gate, entered: entered)
        let artifacts = FailingAudioJournalArtifactAccess(journalURL: root.appendingPathComponent("audio.f32"), failRemoval: false)
        let coordinator = DurableDictationJobCoordinator(
            repositoryProvider: provider,
            maintenanceStore: SQLiteDictationJobMaintenanceStore(
                repositoryProvider: base, audioArtifacts: artifacts,
                historyFileURL: root.appendingPathComponent("history.json")),
            audioJournalArtifactStore: artifacts,
            audioProcessingQueue: AudioProcessingQueue(label: "test.durable.concurrent-admission", qos: .userInitiated))
        let snapshot = makeConfigurationSnapshot()
        let session = UUID()
        let first = Task.detached {
            try coordinator.begin(configuration: snapshot, runtimeMode: .streaming,
                                  sessionID: session, onFailure: { _, _, _ in })
        }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(coordinator.hasActiveJobOrJournal)
        let rejected = expectation(description: "second start returns while first is blocked")
        let second = Task.detached {
            defer { rejected.fulfill() }
            return Result { try coordinator.begin(configuration: snapshot, runtimeMode: .finalize,
                                                   sessionID: UUID(), onFailure: { _, _, _ in }) }
        }
        await fulfillment(of: [rejected], timeout: 2)
        gate.signal()
        gate.signal()
        if case .success = await second.value { XCTFail("Concurrent start should have been rejected.") }
        let firstID = try await first.value
        XCTAssertEqual(try base.openRepository().listJobs(limit: 10).map(\.id), [firstID])
        coordinator.finishAndClearSession(sessionID: session, onError: { _ in })
        await coordinator.waitForJournalFinish()
    }

    func testSecondBeginDoesNotReplaceActiveJobOrCreateAnotherJob() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = SQLiteDictationJobRepositoryProvider(databaseURL: root.appendingPathComponent("jobs.sqlite"))
        let artifacts = FailingAudioJournalArtifactAccess(journalURL: root.appendingPathComponent("audio.f32"), failRemoval: false)
        let coordinator = DurableDictationJobCoordinator(
            repositoryProvider: provider,
            maintenanceStore: SQLiteDictationJobMaintenanceStore(
                repositoryProvider: provider, audioArtifacts: artifacts,
                historyFileURL: root.appendingPathComponent("history.json")),
            audioJournalArtifactStore: artifacts,
            audioProcessingQueue: AudioProcessingQueue(label: "test.durable.admission", qos: .userInitiated))
        let session = UUID()
        let first = try coordinator.begin(configuration: makeConfigurationSnapshot(), runtimeMode: .streaming,
                                          sessionID: session, onFailure: { _, _, _ in })
        XCTAssertThrowsError(try coordinator.begin(configuration: makeConfigurationSnapshot(), runtimeMode: .finalize,
                                                   sessionID: UUID(), onFailure: { _, _, _ in }))
        XCTAssertEqual(coordinator.activeJobIdentity?.jobID, first)
        XCTAssertEqual(try provider.openRepository().listJobs(limit: 10).map(\.id), [first])
        coordinator.finishAndClearSession(sessionID: session, onError: { _ in })
        await coordinator.waitForJournalFinish()
    }

    func testJournalOpenFailureMarksCreatedJobFailedAndReleasesRuntimeOwnership() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("durable-job-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try makeFixture(root: root, failRemoval: false)

        XCTAssertThrowsError(try fixture.coordinator.begin(
            configuration: makeConfigurationSnapshot(),
            runtimeMode: .streaming,
            sessionID: UUID(),
            onFailure: { _, _, _ in }))

        XCTAssertNil(fixture.coordinator.activeJobIdentity)
        XCTAssertFalse(fixture.coordinator.hasActiveJobOrJournal)
        let repository = try fixture.repositoryProvider.openRepository()
        let job = try XCTUnwrap(repository.listJobs(limit: 10).first)
        XCTAssertEqual(job.state, .failed)
        let attempt = try XCTUnwrap(repository.listAttempts(jobID: job.id).first)
        XCTAssertEqual(attempt.state, .failed)
        XCTAssertEqual(attempt.checkpointOffset, 0)
        XCTAssertEqual(attempt.checkpointStage, DictationProcessingCheckpointStage.capture.rawValue)
        XCTAssertNotNil(attempt.failureMessage)
        XCTAssertTrue(try repository.resultRevisions(jobID: job.id).isEmpty)
    }

    func testJournalOpenAndArtifactCleanupFailuresPreserveBothCauses() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("durable-job-start-cleanup-failure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try makeFixture(root: root, failRemoval: true)

        XCTAssertThrowsError(try fixture.coordinator.begin(
            configuration: makeConfigurationSnapshot(),
            runtimeMode: .streaming,
            sessionID: UUID(),
            onFailure: { _, _, _ in })) { error in
            guard let recoveryError = error as? DurableDictationJobStartRecoveryError else {
                XCTFail("Expected a typed audio-journal recovery error, got \(error).")
                return
            }
            XCTAssertFalse(recoveryError.journalStartFailure.isEmpty)
            XCTAssertEqual(recoveryError.recoveryFailures.count, 1)
            XCTAssertTrue(recoveryError.recoveryFailures[0].contains("Unvollständiges Audiojournal"))
        }

        XCTAssertNil(fixture.coordinator.activeJobIdentity)
        let repository = try fixture.repositoryProvider.openRepository()
        let job = try XCTUnwrap(repository.listJobs(limit: 10).first)
        XCTAssertEqual(job.state, .failed)
        let attempt = try XCTUnwrap(repository.listAttempts(jobID: job.id).first)
        XCTAssertEqual(attempt.state, .failed)
    }

    private func makeFixture(
        root: URL,
        failRemoval: Bool
    ) throws -> (repositoryProvider: SQLiteDictationJobRepositoryProvider,
                 coordinator: DurableDictationJobCoordinator) {
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(
            databaseURL: root.appendingPathComponent("jobs.sqlite"))
        let artifacts = FailingAudioJournalArtifactAccess(
            journalURL: root.appendingPathComponent("missing-parent/recording.f32"),
            failRemoval: failRemoval)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: artifacts,
            historyFileURL: root.appendingPathComponent("history.json"))
        let coordinator = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: artifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.journal-start-failure-\(UUID().uuidString)",
                qos: .userInitiated))
        return (repositoryProvider, coordinator)
    }

    private func makeConfigurationSnapshot() -> DictationConfigurationSnapshot {
        DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1,
            pipelineVersion: 1,
            modelProviderID: "local",
            modelID: "whisper-small",
            modelRevision: nil,
            languageCode: "de",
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

private struct FailingAudioJournalArtifactAccess: AudioJournalArtifactAccessing {
    let journalURL: URL
    let failRemoval: Bool

    func ensureDirectory() throws {}

    func audioJournalURL(jobID: UUID) -> URL {
        journalURL
    }

    func temporaryFinalizationWAVURL(jobID: UUID) -> URL {
        journalURL
    }

    func containsJournal(jobID: UUID) throws -> Bool { false }

    func hasConfirmedAudio(jobID: UUID, sampleCount: Int64) throws -> Bool { false }

    func acquireAudioJournalReadLease(jobID: UUID) throws -> AudioJournalReadLease {
        AudioJournalReadLease(releaseOperation: {})
    }

    func acquireAudioJournalWriteLease(jobID: UUID) throws -> AudioJournalWriteLease {
        AudioJournalWriteLease(releaseOperation: {})
    }

    func removeAudioJournal(jobID: UUID) throws {
        if failRemoval { throw AudioJournalRemovalFailure() }
    }

    func removeTemporaryFinalizationWAV(at url: URL) throws {}

    func cleanupOrphanedAudioArtifacts(knownJobIDs: Set<UUID>) throws -> Int { 0 }
}

private struct AudioJournalRemovalFailure: Error, LocalizedError, Sendable {
    var errorDescription: String? { "injected audio cleanup failure" }
}

private struct BlockingRepositoryProvider: DictationJobRepositoryProviding {
    let base: SQLiteDictationJobRepositoryProvider
    let gate: DispatchSemaphore
    let entered: XCTestExpectation
    func openRepository() throws -> any DictationJobRepository {
        entered.fulfill()
        gate.wait()
        return try base.openRepository()
    }
}
