import AIProcessingCore
import ASRCore
import AudioCore
import DictationOrchestrationCore
import Foundation
import JobPersistence
import SQLite3
import XCTest
@testable import AppShellSupport

final class DictationReprocessingCheckpointTests: XCTestCase {
    func testReprocessingModelRevisionCompatibility() {
        XCTAssertTrue(DictationReprocessingAudioTranscriber.isCompatibleRevision(saved: nil, installed: "revision"))
        XCTAssertTrue(DictationReprocessingAudioTranscriber.isCompatibleRevision(saved: nil, installed: nil))
        XCTAssertTrue(DictationReprocessingAudioTranscriber.isCompatibleRevision(saved: "revision", installed: "revision"))
        XCTAssertFalse(DictationReprocessingAudioTranscriber.isCompatibleRevision(saved: "revision", installed: "other"))
        XCTAssertFalse(DictationReprocessingAudioTranscriber.isCompatibleRevision(saved: "revision", installed: nil))
    }

    func testActiveResultSnapshotUsesItsOwnAttempt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let id = UUID()
        let date = Date()
        let first = DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .finalize, state: .succeeded,
            configuration: makeSnapshot(), createdAt: date, updatedAt: date,
            checkpointStage: nil, checkpointOffset: 0, failureMessage: nil)
        try repository.createJobAndAttempt(job: DictationJob(id: id, createdAt: date, updatedAt: date,
            state: .processing, activeResultRevisionID: nil), attempt: first)
        _ = try repository.appendResultRevision(jobID: id, attemptID: first.id, transcript: "first", createdAt: date)
        let encoded = try JSONEncoder().encode(makeSnapshot())
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        fields["languageCode"] = "en"
        fields["modelID"] = "different-model"
        let secondConfiguration = try JSONDecoder().decode(DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: fields))
        let second = DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .reprocess, state: .running,
            configuration: secondConfiguration, createdAt: date.addingTimeInterval(10),
            updatedAt: date.addingTimeInterval(10), checkpointStage: nil, checkpointOffset: 0, failureMessage: nil)
        try repository.beginAttempt(second, updatedAt: date.addingTimeInterval(10))
        _ = try repository.appendResultRevision(jobID: id, attemptID: second.id, transcript: "second", createdAt: date.addingTimeInterval(10))
        let provider = SQLiteDictationJobRepositoryProvider(databaseURL: url)
        let artifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenance = SQLiteDictationJobMaintenanceStore(repositoryProvider: provider, audioArtifacts: artifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let store = DurableDictationJobCoordinator(repositoryProvider: provider, maintenanceStore: maintenance,
            audioJournalArtifactStore: artifacts, audioProcessingQueue: AudioProcessingQueue(label: "test.provenance", qos: .userInitiated))
        let snapshot = try store.loadReprocessingSnapshot(jobID: id)
        XCTAssertEqual(snapshot.sourceAttempt.id, second.id)
        XCTAssertEqual(snapshot.activeResult?.transcript, "first")
        XCTAssertEqual(snapshot.activeAttempt?.id, first.id)
        XCTAssertEqual(snapshot.activeAttempt?.configuration, first.configuration)
        var bound = DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .reprocess, state: .running,
            configuration: first.configuration, createdAt: date.addingTimeInterval(20),
            updatedAt: date.addingTimeInterval(20), checkpointStage: DictationProcessingCheckpointStage.text.rawValue,
            checkpointOffset: 16_000, failureMessage: nil)
        bound.sourceResultRevisionID = snapshot.activeResult?.id
        try repository.beginAttempt(bound, updatedAt: bound.updatedAt)
        try repository.transitionJobAndAttempt(jobID: id, attemptID: bound.id, jobState: .interrupted,
            attemptState: .interrupted, checkpointStage: nil, failureMessage: nil, updatedAt: bound.updatedAt)
        let replacement = try XCTUnwrap(repository.resultRevisions(jobID: id).first(where: { $0.transcript == "second" }))
        try repository.activateResultRevision(jobID: id, revisionID: replacement.id)
        try [Float](repeating: 0.01, count: 16_000).withUnsafeBytes {
            try Data($0).write(to: artifacts.audioJournalURL(jobID: id))
        }
        let coordinator = DictationReprocessingCoordinator(jobStore: store, audioArtifacts: artifacts,
            speechModelArtifactLocator: SpeechModelArtifactLocator(), finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService() }, publishFinalTranscript: { _ in },
            publishDiagnostic: { _ in }, publishProcessingOutcome: { _ in },
            injectedOperation: nil, audioTranscriptionOperation: { _, _ in
                XCTFail("Gebundener Text muss Vorrang vor Audio haben.")
                return FinalTranscript(text: "unexpected", segments: [], language: nil)
            })
        let task = try XCTUnwrap(coordinator.start(jobID: id))
        try await coordinator.waitForCompletion(of: task)
        let attempts = try repository.listAttempts(jobID: id)
        let resumed = try XCTUnwrap(attempts.first(where: { $0.id != bound.id && $0.sourceResultRevisionID == bound.sourceResultRevisionID }))
        XCTAssertEqual(resumed.configuration, first.configuration)
        XCTAssertEqual(try repository.resultRevisions(jobID: id).first(where: { $0.attemptID == resumed.id })?.transcript, "first")
    }

    func testResumeRejectsMissingBoundRevisionEvenWithAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let id = UUID()
        let date = Date()
        let first = DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .finalize, state: .succeeded,
            configuration: makeSnapshot(), createdAt: date, updatedAt: date,
            checkpointStage: nil, checkpointOffset: 0, failureMessage: nil)
        try repository.createJobAndAttempt(job: DictationJob(id: id, createdAt: date, updatedAt: date,
            state: .processing, activeResultRevisionID: nil), attempt: first)
        _ = try repository.appendResultRevision(jobID: id, attemptID: first.id, transcript: "first", createdAt: date)
        let encoded = try JSONEncoder().encode(makeSnapshot())
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        fields["languageCode"] = "en"
        fields["modelID"] = "different-model"
        let secondConfiguration = try JSONDecoder().decode(DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: fields))
        let second = DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .reprocess, state: .running,
            configuration: secondConfiguration, createdAt: date.addingTimeInterval(10),
            updatedAt: date.addingTimeInterval(10), checkpointStage: nil, checkpointOffset: 0, failureMessage: nil)
        try repository.beginAttempt(second, updatedAt: date.addingTimeInterval(10))
        _ = try repository.appendResultRevision(jobID: id, attemptID: second.id, transcript: "second", createdAt: date.addingTimeInterval(10))
        let provider = SQLiteDictationJobRepositoryProvider(databaseURL: url)
        let artifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenance = SQLiteDictationJobMaintenanceStore(repositoryProvider: provider, audioArtifacts: artifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let store = DurableDictationJobCoordinator(repositoryProvider: provider, maintenanceStore: maintenance,
            audioJournalArtifactStore: artifacts, audioProcessingQueue: AudioProcessingQueue(label: "test.provenance", qos: .userInitiated))
        let snapshot = try store.loadReprocessingSnapshot(jobID: id)
        XCTAssertEqual(snapshot.sourceAttempt.id, second.id)
        let revisions = try repository.resultRevisions(jobID: id)
        let original = try XCTUnwrap(revisions.first(where: { $0.transcript == "first" }))
        let replacement = try XCTUnwrap(revisions.first(where: { $0.transcript == "second" }))
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        let handle = try XCTUnwrap(database)
        defer { sqlite3_close(handle) }
        var bound = DictationProcessingAttempt(id: UUID(), jobID: id, pipeline: .reprocess, state: .running,
            configuration: first.configuration, createdAt: date.addingTimeInterval(20),
            updatedAt: date.addingTimeInterval(20), checkpointStage: DictationProcessingCheckpointStage.text.rawValue,
            checkpointOffset: 16000, failureMessage: nil)
        bound.sourceResultRevisionID = original.id
        try repository.beginAttempt(bound, updatedAt: bound.updatedAt)
        try repository.transitionJobAndAttempt(jobID: id, attemptID: bound.id, jobState: .interrupted,
            attemptState: .interrupted, checkpointStage: nil, failureMessage: nil, updatedAt: bound.updatedAt)
        XCTAssertEqual(sqlite3_exec(handle, "BEGIN; UPDATE result_revisions SET is_active = 0 WHERE job_id = '\(id.uuidString)'; UPDATE result_revisions SET is_active = 1 WHERE id = '\(replacement.id.uuidString)'; UPDATE jobs SET active_result_revision_id = '\(replacement.id.uuidString)' WHERE id = '\(id.uuidString)'; COMMIT;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try store.loadReprocessingSnapshot(jobID: id).activeResult?.id, replacement.id)
        let audioURL = artifacts.audioJournalURL(jobID: id)
        try [Float](repeating: 0.01, count: 16000).withUnsafeBytes { try Data($0).write(to: audioURL) }
        let coordinator = DictationReprocessingCoordinator(jobStore: store, audioArtifacts: artifacts,
            speechModelArtifactLocator: SpeechModelArtifactLocator(), finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService() }, publishFinalTranscript: { _ in },
            publishDiagnostic: { _ in }, publishProcessingOutcome: { _ in },
            injectedOperation: nil, audioTranscriptionOperation: { _, _ in
                XCTFail("Bound text must take precedence over audio")
                return FinalTranscript(text: "unexpected", segments: [], language: nil)
            })
        XCTAssertEqual(sqlite3_exec(handle, "DELETE FROM result_revisions WHERE id = '\(try XCTUnwrap(bound.sourceResultRevisionID).uuidString)'", nil, nil, nil), SQLITE_OK)
        let task = try XCTUnwrap(coordinator.start(jobID: id))
        do {
            try await coordinator.waitForCompletion(of: task)
            XCTFail("Missing bound source must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Quellrevision"))
        }
        XCTAssertEqual(try repository.listAttempts(jobID: id).count, 3)
    }

    func testRecoveryProjectionDisablesAudioReprocessingWhenSavedModelArtifactIsMissing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recovery-missing-asr-artifact-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let modelDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDirectoryURL, withIntermediateDirectories: true)

        let summary = try makeRecoverySummary(root: root, modelDirectoryURL: modelDirectoryURL)

        XCTAssertTrue(summary.hasConfirmedAudio)
        XCTAssertFalse(summary.canReprocessAudio)
        XCTAssertEqual(
            summary.audioReprocessingUnavailableReason,
            .modelArtifactMissing(modelID: LocalVoiceModelCatalog.defaultModelID))
    }

    func testRecoveryProjectionKeepsAudioReprocessingAvailableWhenSavedModelArtifactExists() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recovery-existing-asr-artifact-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let modelDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDirectoryURL, withIntermediateDirectories: true)
        let descriptor = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID, includeParakeet: true))
        let modelFileName = try XCTUnwrap(descriptor.localFileName)
        try Data([0x01]).write(to: modelDirectoryURL.appendingPathComponent(modelFileName))

        let summary = try makeRecoverySummary(root: root, modelDirectoryURL: modelDirectoryURL)

        XCTAssertTrue(summary.hasConfirmedAudio)
        XCTAssertTrue(summary.canReprocessAudio)
        XCTAssertNil(summary.audioReprocessingUnavailableReason)
    }

    func testReprocessingRejectsJobAlreadyMarkedForDeletion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reprocess-deleting-job-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .succeeded,
            configuration: makeSnapshot(), createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.complete.rawValue,
            checkpointOffset: 0, failureMessage: nil)
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .completed, activeResultRevisionID: nil),
            attempt: attempt)
        try repository.beginJobDeletion(id: jobID, updatedAt: createdAt.addingTimeInterval(1))

        let tracker = ReprocessingTracker()
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let jobStore = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.reprocess-deleting-job",
                qos: .userInitiated))
        let coordinator = DictationReprocessingCoordinator(
            jobStore: jobStore,
            audioArtifacts: jobStore.audioJournalArtifactStore,
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService() },
            publishFinalTranscript: { event in tracker.recordPublishedTranscript(event.text) },
            publishDiagnostic: { _ in },
            publishProcessingOutcome: { _ in },
            injectedOperation: nil,
            audioTranscriptionOperation: { _, _ in
                tracker.recordTranscription()
                return FinalTranscript(text: "unexpected", segments: [], language: nil)
            })

        let task = try XCTUnwrap(coordinator.start(jobID: jobID))
        do {
            try await coordinator.waitForCompletion(of: task)
            XCTFail("A deleting job must not be reprocessed.")
        } catch let error as JobPersistenceError {
            guard case .invalidData(let message) = error else {
                return XCTFail("Unexpected persistence error: \(error)")
            }
            XCTAssertTrue(message.contains("wird gelöscht"))
        }

        XCTAssertEqual(try repository.job(id: jobID).state, .deleting)
        XCTAssertEqual(try repository.listAttempts(jobID: jobID).count, 1)
        XCTAssertEqual(try repository.resultRevisions(jobID: jobID).count, 0)
        XCTAssertEqual(tracker.transcriptionCount, 0)
        XCTAssertNil(tracker.publishedTranscript)
    }

    func testLegacySnapshotBlocksAudioASRAndKeepsSavedTextReprocessingAvailable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reprocess-legacy-snapshot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .failed,
            configuration: try makeLegacySnapshot(), createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.asr.rawValue,
            checkpointOffset: 16_000, failureMessage: "interrupted")
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .interrupted, activeResultRevisionID: nil),
            attempt: attempt)
        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        let audioSamples = [Float](repeating: 0.01, count: 16_000)
        try audioSamples.withUnsafeBytes { try Data($0).write(to: audioURL) }

        let tracker = ReprocessingTracker()
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let legacySummary = try XCTUnwrap(
            maintenanceStore.loadRecoverableDictations().first(where: { $0.id == jobID }))
        XCTAssertTrue(legacySummary.hasConfirmedAudio)
        XCTAssertFalse(legacySummary.canReprocessAudio)
        XCTAssertFalse(legacySummary.canReprocessText)
        let jobStore = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.reprocess-legacy-snapshot",
                qos: .userInitiated))
        let finalTextProcessing = RecordingFinalTextProcessing()
        let coordinator = DictationReprocessingCoordinator(
            jobStore: jobStore,
            audioArtifacts: jobStore.audioJournalArtifactStore,
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            finalTextProcessing: finalTextProcessing,
            aiServiceProvider: { AIProcessingService() },
            publishFinalTranscript: { event in tracker.recordPublishedTranscript(event.text) },
            publishDiagnostic: { _ in },
            publishProcessingOutcome: { _ in },
            injectedOperation: nil,
            audioTranscriptionOperation: { _, _ in
                tracker.recordTranscription()
                return FinalTranscript(text: "unexpected", segments: [], language: nil)
            })

        let task = try XCTUnwrap(coordinator.start(jobID: jobID))
        do {
            try await coordinator.waitForCompletion(of: task)
            XCTFail("Legacy audio must not be reprocessed without its saved ASR/audio options.")
        } catch let error as JobPersistenceError {
            guard case .invalidData(let message) = error else {
                return XCTFail("Unexpected persistence error: \(error)")
            }
            XCTAssertTrue(message.contains("ursprünglichen Audio- und ASR-Einstellungen"))
        }

        XCTAssertEqual(try repository.listAttempts(jobID: jobID).count, 1)
        XCTAssertEqual(tracker.transcriptionCount, 0)
        XCTAssertNil(tracker.publishedTranscript)

        let textJobID = UUID()
        let textAttempt = DictationProcessingAttempt(
            id: UUID(), jobID: textJobID, pipeline: .finalize, state: .failed,
            configuration: try makeLegacySnapshot(), createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.asr.rawValue,
            checkpointOffset: 16_000, failureMessage: "interrupted")
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: textJobID, createdAt: createdAt, updatedAt: createdAt,
                state: .interrupted, activeResultRevisionID: nil),
            attempt: textAttempt)
        _ = try repository.appendResultRevision(
            jobID: textJobID,
            attemptID: textAttempt.id,
            transcript: "Gesichertes Alttranskript",
            createdAt: createdAt)
        let textAudioURL = audioDirectory.appendingPathComponent("\(textJobID.uuidString).f32")
        try audioSamples.withUnsafeBytes { try Data($0).write(to: textAudioURL) }

        let textTask = try XCTUnwrap(coordinator.start(jobID: textJobID))
        try await coordinator.waitForCompletion(of: textTask)

        XCTAssertEqual(tracker.transcriptionCount, 0)
        XCTAssertNil(tracker.publishedTranscript)
        let textRevisions = try repository.resultRevisions(jobID: textJobID)
        XCTAssertEqual(textRevisions.count, 2)
        XCTAssertEqual(textRevisions.first(where: { !$0.isActive })?.transcript, "Gesichertes Alttranskript")
        XCTAssertEqual(textRevisions.first(where: \.isActive)?.transcript, "Gesichertes Alttranskript")
        XCTAssertEqual(try repository.listAttempts(jobID: textJobID).count, 2)
        XCTAssertEqual(finalTextProcessing.callCount, 1)
    }

    func testAudioReprocessingPersistsASRCheckpointAndRetrySkipsRecognition() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reprocess-asr-checkpoint-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let initialDate = Date(timeIntervalSince1970: 1_700_000_000)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .succeeded,
            configuration: makeSnapshot(), createdAt: initialDate, updatedAt: initialDate,
            checkpointStage: DictationProcessingCheckpointStage.complete.rawValue,
            checkpointOffset: 16_000, failureMessage: nil)
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: initialDate, updatedAt: initialDate,
                state: .completed, activeResultRevisionID: nil),
            attempt: attempt)
        _ = try repository.appendResultRevision(
            jobID: jobID, attemptID: attempt.id, transcript: "previous result", createdAt: initialDate)
        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        let audioSamples = [Float](repeating: 0.01, count: 16_000)
        try audioSamples.withUnsafeBytes { try Data($0).write(to: audioURL) }

        let tracker = ReprocessingTracker()
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let jobStore = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.reprocess-checkpoint",
                qos: .userInitiated))
        let coordinator = DictationReprocessingCoordinator(
            jobStore: jobStore,
            audioArtifacts: jobStore.audioJournalArtifactStore,
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: {
                if tracker.recordAIProviderCall() == 1 {
                    let latestAttempt = try XCTUnwrap(
                        repository.listAttempts(jobID: jobID).max(by: { $0.updatedAt < $1.updatedAt }))
                    XCTAssertEqual(latestAttempt.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)
                    XCTAssertEqual(latestAttempt.asrTranscript, "recognized once")
                    XCTAssertEqual(latestAttempt.recognizedLanguageCode, "de")
                    throw SimulatedTextPipelineInterruption()
                }
                return AIProcessingService()
            },
            publishFinalTranscript: { event in tracker.recordPublishedTranscript(event.text) },
            publishDiagnostic: { _ in },
            publishProcessingOutcome: { _ in },
            injectedOperation: nil,
            audioTranscriptionOperation: { _, wavURL in
                XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path))
                tracker.recordTranscription()
                return FinalTranscript(text: "recognized once", segments: [], language: nil)
            })

        let firstTask = try XCTUnwrap(coordinator.start(jobID: jobID))
        do {
            try await coordinator.waitForCompletion(of: firstTask)
            XCTFail("The first text stage should be interrupted after its ASR checkpoint.")
        } catch is SimulatedTextPipelineInterruption {
            // The ASR result must remain available for the next attempt.
        }

        let interruptedAttempt = try XCTUnwrap(
            repository.listAttempts(jobID: jobID).max(by: { $0.updatedAt < $1.updatedAt }))
        XCTAssertEqual(interruptedAttempt.state, .failed)
        XCTAssertEqual(interruptedAttempt.asrTranscript, "recognized once")
        XCTAssertEqual(interruptedAttempt.recognizedLanguageCode, "de")
        XCTAssertEqual(interruptedAttempt.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)

        let retryTask = try XCTUnwrap(coordinator.start(jobID: jobID))
        try await coordinator.waitForCompletion(of: retryTask)

        XCTAssertEqual(tracker.transcriptionCount, 1)
        XCTAssertEqual(tracker.aiProviderCallCount, 2)
        XCTAssertNil(tracker.publishedTranscript)
        let revisions = try repository.resultRevisions(jobID: jobID)
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "previous result")
        XCTAssertEqual(revisions.first(where: { !$0.isActive })?.transcript, "recognized once")
        XCTAssertEqual(try repository.attempt(id: interruptedAttempt.id).asrTranscript, "recognized once")
        let completedAttempt = try XCTUnwrap(repository.listAttempts(jobID: jobID).first(where: { $0.state == .succeeded && $0.id != attempt.id }))
        XCTAssertNil(completedAttempt.asrTranscript)
    }

    func testSuccessfulAudioReprocessingAppliesImmediateRetentionAfterReleasingReadLease() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reprocess-immediate-audio-retention-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .succeeded,
            configuration: makeSnapshot(), createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.complete.rawValue,
            checkpointOffset: 16_000, failureMessage: nil)
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .completed, activeResultRevisionID: nil),
            attempt: attempt)
        _ = try repository.appendResultRevision(
            jobID: jobID, attemptID: attempt.id, transcript: "Previous transcript", createdAt: createdAt)

        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        let audioSamples = [Float](repeating: 0.01, count: 16_000)
        try audioSamples.withUnsafeBytes { try Data($0).write(to: audioURL) }

        let tracker = ReprocessingTracker()
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        maintenanceStore.setAudioRetentionPolicy(.immediately)
        let jobStore = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.reprocess-immediate-audio-retention",
                qos: .userInitiated))
        let coordinator = DictationReprocessingCoordinator(
            jobStore: jobStore,
            audioArtifacts: jobStore.audioJournalArtifactStore,
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService() },
            publishFinalTranscript: { event in tracker.recordPublishedTranscript(event.text) },
            publishDiagnostic: { message in tracker.recordDiagnostic(message) },
            publishProcessingOutcome: { _ in },
            injectedOperation: nil,
            audioTranscriptionOperation: { _, _ in
                tracker.recordTranscription()
                return FinalTranscript(text: "Reprocessed transcript", segments: [], language: "de")
            })

        let task = try XCTUnwrap(coordinator.start(jobID: jobID))
        try await coordinator.waitForCompletion(of: task)

        XCTAssertEqual(tracker.transcriptionCount, 1)
        XCTAssertNil(tracker.publishedTranscript)
        let revisions = try repository.resultRevisions(jobID: jobID)
        XCTAssertEqual(revisions.first(where: { !$0.isActive })?.transcript, "Reprocessed transcript")
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertTrue(tracker.diagnostics.contains { $0.contains("aktive Version bleibt unverändert") })
    }

    func testReprocessingReportsSavedAIProviderMismatchAndKeepsText() async throws {
        let (tracker, provider) = try await runTextReprocessingWithAI(
            snapshot: makeAISnapshot(providerID: "saved-provider", modelID: "saved-provider::model"),
            provider: CountingAIProvider(
                id: "current-provider",
                model: AIModelDescriptor(
                    id: "saved-provider::model",
                    providerID: "current-provider",
                    requestModelID: "model",
                    displayName: "Current model",
                    providerKind: .remoteAPI,
                    availability: .available,
                    quickSettingsEligible: true)))

        XCTAssertNil(tracker.publishedTranscript)
        XCTAssertEqual(provider.callCount, 0)
        guard case .failedFallback(let text, let modelID, let reason)? = tracker.processingOutcome else {
            return XCTFail("Expected a visible AI fallback outcome for the provider mismatch.")
        }
        XCTAssertEqual(text, "Saved source text")
        XCTAssertEqual(modelID, "saved-provider::model")
        XCTAssertTrue(reason.contains("selected provider saved-provider"))
    }

    func testReprocessingUsesAvailableSavedAIProviderAndModel() async throws {
        let (tracker, provider) = try await runTextReprocessingWithAI(
            snapshot: makeAISnapshot(providerID: "saved-provider", modelID: "saved-provider::model"),
            provider: CountingAIProvider(
                id: "saved-provider",
                model: AIModelDescriptor(
                    id: "saved-provider::model",
                    providerID: "saved-provider",
                    requestModelID: "model",
                    displayName: "Saved model",
                    providerKind: .remoteAPI,
                    availability: .available,
                    quickSettingsEligible: true)))

        XCTAssertEqual(provider.callCount, 1)
        XCTAssertNil(tracker.publishedTranscript)
        guard case .processed(_, "saved-provider::model")? = tracker.processingOutcome else {
            return XCTFail("Expected the saved, available model to process the transcript.")
        }
    }

    func testReprocessingPreservesTextAndVersionWhenProviderReturnsHTTPFailure() async throws {
        let provider = CountingAIProvider(id: "saved-provider", model: AIModelDescriptor(
            id: "saved-provider::model", providerID: "saved-provider", requestModelID: "model",
            displayName: "Saved model", providerKind: .remoteAPI, availability: .available,
            quickSettingsEligible: true))
        provider.setFailureStatus(429)
        let (tracker, _) = try await runTextReprocessingWithAI(
            snapshot: makeAISnapshot(providerID: "saved-provider", modelID: "saved-provider::model"),
            provider: provider)
        XCTAssertEqual(provider.callCount, 1)
        guard case .httpFailure(let text, _, let status)? = tracker.processingOutcome else {
            return XCTFail("Expected a typed HTTP fallback after reprocessing.")
        }
        XCTAssertEqual(text, "Saved source text")
        XCTAssertEqual(status, 429)
        XCTAssertNil(tracker.publishedTranscript)
    }

    func testReprocessingReportsUnavailableSavedAIModelAndKeepsText() async throws {
        let (tracker, provider) = try await runTextReprocessingWithAI(
            snapshot: makeAISnapshot(providerID: "saved-provider", modelID: "saved-provider::model"),
            provider: CountingAIProvider(
                id: "saved-provider",
                model: AIModelDescriptor(
                    id: "saved-provider::model",
                    providerID: "saved-provider",
                    requestModelID: "model",
                    displayName: "Unavailable model",
                    providerKind: .remoteAPI,
                    availability: .unavailable(reason: "provider removed the model"),
                    quickSettingsEligible: true)))

        XCTAssertNil(tracker.publishedTranscript)
        XCTAssertEqual(provider.callCount, 0)
        guard case .failedFallback(let text, let modelID, let reason)? = tracker.processingOutcome else {
            return XCTFail("Expected a visible AI fallback outcome for the unavailable saved model.")
        }
        XCTAssertEqual(text, "Saved source text")
        XCTAssertEqual(modelID, "saved-provider::model")
        XCTAssertTrue(reason.contains("provider removed the model"))
    }

    func testReprocessingReportsSavedAIModelMissingFromCatalogAndKeepsText() async throws {
        let (tracker, provider) = try await runTextReprocessingWithAI(
            snapshot: makeAISnapshot(providerID: "saved-provider", modelID: "saved-provider::model"),
            provider: CountingAIProvider(id: "saved-provider", model: nil))

        XCTAssertNil(tracker.publishedTranscript)
        XCTAssertEqual(provider.callCount, 0)
        guard case .failedFallback(let text, let modelID, let reason)? = tracker.processingOutcome else {
            return XCTFail("Expected a visible AI fallback outcome for the missing saved model.")
        }
        XCTAssertEqual(text, "Saved source text")
        XCTAssertEqual(modelID, "saved-provider::model")
        XCTAssertTrue(reason.contains("not available in the configured provider catalog"))
    }

    private func runTextReprocessingWithAI(
        snapshot: DictationConfigurationSnapshot,
        provider: CountingAIProvider
    ) async throws -> (ReprocessingTracker, CountingAIProvider) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reprocess-ai-provenance-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .succeeded,
            configuration: snapshot, createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.complete.rawValue,
            checkpointOffset: 0, failureMessage: nil)
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .completed, activeResultRevisionID: nil),
            attempt: attempt)
        _ = try repository.appendResultRevision(
            jobID: jobID,
            attemptID: attempt.id,
            transcript: "Saved source text",
            createdAt: createdAt)

        let tracker = ReprocessingTracker()
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let jobStore = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.reprocess-ai-provenance",
                qos: .userInitiated))
        let coordinator = DictationReprocessingCoordinator(
            jobStore: jobStore,
            audioArtifacts: jobStore.audioJournalArtifactStore,
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService(providers: [provider]) },
            publishFinalTranscript: { event in tracker.recordPublishedTranscript(event.text) },
            publishDiagnostic: { _ in },
            publishProcessingOutcome: { outcome in tracker.recordProcessingOutcome(outcome) },
            injectedOperation: nil,
            audioTranscriptionOperation: nil)

        let task = try XCTUnwrap(coordinator.start(jobID: jobID))
        try await coordinator.waitForCompletion(of: task)
        let revisions = try repository.resultRevisions(jobID: jobID)
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "Saved source text")
        XCTAssertEqual(revisions.first(where: { !$0.isActive })?.transcript,
                       provider.callCount == 0 || provider.failureStatus != nil ? "Saved source text" : "AI reprocessed source text")
        return (tracker, provider)
    }

    private func makeAISnapshot(
        providerID: String,
        modelID: String
    ) throws -> DictationConfigurationSnapshot {
        let data = try JSONEncoder().encode(makeSnapshot())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["aiProviderID"] = providerID
        object["aiModelID"] = modelID
        var aiOptions = try XCTUnwrap(object["aiOptions"] as? [String: Any])
        aiOptions["enabled"] = true
        aiOptions["applyToFinalResult"] = true
        aiOptions["cleanupEnabled"] = true
        aiOptions["cleanupIntensity"] = 0.8
        object["aiOptions"] = aiOptions
        return try JSONDecoder().decode(
            DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
    }

    private func makeRecoverySummary(
        root: URL,
        modelDirectoryURL: URL
    ) throws -> RecoverableDictationSummary {
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)

        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let attempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .interrupted,
            configuration: makeSnapshot(), createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.asr.rawValue,
            checkpointOffset: 16, failureMessage: "interrupted")
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .interrupted, activeResultRevisionID: nil),
            attempt: attempt)
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        try Data(repeating: 0, count: 16 * MemoryLayout<Float>.size)
            .write(to: audioArtifacts.audioJournalURL(jobID: jobID))
        let modelArtifactLocator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { modelDirectoryURL },
            parakeetModelURLProvider: { fileName in modelDirectoryURL.appendingPathComponent(fileName) },
            nativeModelURLProvider: { modelID in modelDirectoryURL.appendingPathComponent(modelID) })
        let store = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: SQLiteDictationJobRepositoryProvider(databaseURL: databaseURL),
            audioArtifacts: audioArtifacts,
            historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root),
            modelArtifactLocator: modelArtifactLocator)

        return try XCTUnwrap(store.loadRecoverableDictations().first(where: { $0.id == jobID }))
    }

    private func makeSnapshot() -> DictationConfigurationSnapshot {
        DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1, pipelineVersion: 1,
            modelProviderID: VoiceProviderID.whisperCpp.rawValue,
            modelID: LocalVoiceModelCatalog.defaultModelID, modelRevision: nil,
            languageCode: "de", translationEnabled: false, preprocessingVersion: 1,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: false, silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false, noiseSuppressionLevel: 0),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: "quality", effectiveThreadCount: 4,
                effectiveBeamSize: 1, effectiveChunkMilliseconds: 500,
                maximumRecordingDurationSeconds: nil),
            aiProviderID: nil, aiModelID: nil, snippetRules: [], dictionaryTerms: [],
            aiOptions: SnapshotAIOptions(
                enabled: false, applyDuringLiveInsertion: false, applyToFinalResult: false,
                revisionGoal: "cleanup", formattingMode: "asSpoken", writingStyle: "none",
                salutation: "none", cleanupEnabled: false, cleanupIntensity: 0,
                toneAdjustmentEnabled: false, salutationAdjustmentEnabled: false,
                formatAdaptationEnabled: false),
            asrPrompt: nil)
    }

    private func makeLegacySnapshot() throws -> DictationConfigurationSnapshot {
        let data = try JSONEncoder().encode(makeSnapshot())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["dictionaryTerms"] = [[
            "id": UUID().uuidString,
            "term": "Cortexa",
            "category": "product",
            "languageCode": "de"
        ]]
        object["aiPromptContext"] = "Historischer Kontext"
        object.removeValue(forKey: "audioProcessing")
        object.removeValue(forKey: "asrOptions")
        object["livePromptContext"] = "historical private context"
        object["finalPromptContext"] = "historical private context"
        return try JSONDecoder().decode(
            DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
    }

    private struct SimulatedTextPipelineInterruption: Error {}

    private final class RecordingFinalTextProcessing: FinalTextProcessing, @unchecked Sendable {
        private let lock = NSLock()
        private var storedCallCount = 0

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return storedCallCount
        }

        func process(text: String, input: FinalTextPipelineInput) async -> FinalTextPipelineResult {
            recordCall()
            return await FinalTextPipeline().process(text: text, input: input)
        }

        private func recordCall() {
            lock.lock()
            defer { lock.unlock() }
            storedCallCount += 1
        }
    }

    private final class ReprocessingTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var storedTranscriptionCount = 0
        private var storedAIProviderCallCount = 0
        private var storedPublishedTranscript: String?
        private var storedProcessingOutcome: AIProcessingOutcome?
        private var storedDiagnostics: [String] = []

        var transcriptionCount: Int { withLock { storedTranscriptionCount } }
        var aiProviderCallCount: Int { withLock { storedAIProviderCallCount } }
        var publishedTranscript: String? { withLock { storedPublishedTranscript } }
        var processingOutcome: AIProcessingOutcome? { withLock { storedProcessingOutcome } }
        var diagnostics: [String] { withLock { storedDiagnostics } }

        func recordTranscription() { withLock { storedTranscriptionCount += 1 } }
        func recordAIProviderCall() -> Int {
            withLock {
                storedAIProviderCallCount += 1
                return storedAIProviderCallCount
            }
        }
        func recordPublishedTranscript(_ transcript: String) {
            withLock { storedPublishedTranscript = transcript }
        }
        func recordProcessingOutcome(_ outcome: AIProcessingOutcome) {
            withLock { storedProcessingOutcome = outcome }
        }
        func recordDiagnostic(_ diagnostic: String) {
            withLock { storedDiagnostics.append(diagnostic) }
        }

        private func withLock<T>(_ operation: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return operation()
        }
    }

    private final class CountingAIProvider: AITextProcessingProviding, @unchecked Sendable {
        let providerID: String
        let providerKind: AIProviderKind = .remoteAPI
        private let model: AIModelDescriptor?
        private let lock = NSLock()
        private var storedCallCount = 0
        private var storedFailureStatus: Int?

        var failureStatus: Int? {
            lock.lock()
            defer { lock.unlock() }
            return storedFailureStatus
        }

        func setFailureStatus(_ status: Int) {
            lock.lock()
            defer { lock.unlock() }
            storedFailureStatus = status
        }

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return storedCallCount
        }

        init(id: String, model: AIModelDescriptor?) {
            providerID = id
            self.model = model
        }

        func models() -> [AIModelDescriptor] { model.map { [$0] } ?? [] }

        func process(_ request: AIProcessingRequest, model: AIModelDescriptor) async throws -> String {
            recordCall()
            if let status = failureStatus { throw AIProcessingError.remoteHTTPStatus(status) }
            return "AI reprocessed source text"
        }

        private func recordCall() {
            lock.lock()
            defer { lock.unlock() }
            storedCallCount += 1
        }
    }
}
