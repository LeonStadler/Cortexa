import AIProcessingCore
import ASRCore
import AudioCore
import Darwin
import DictationOrchestrationCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class JournalCrashRecoveryTests: XCTestCase {
    func testProcessDeathAfterPendingDeliveryKeepsOutcomeUncertainAndRecoverable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("delivery-crash-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let jobID = UUID()
        let attemptID = UUID()
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .processing, activeResultRevisionID: nil),
            attempt: DictationProcessingAttempt(
                id: attemptID, jobID: jobID, pipeline: .finalize, state: .running,
                configuration: makeReprocessingSnapshot(), createdAt: createdAt,
                updatedAt: createdAt, checkpointStage: DictationProcessingCheckpointStage.text.rawValue,
                checkpointOffset: 0, failureMessage: nil))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xctest", "-XCTest",
                             "AppShellSupportTests.JournalCrashRecoveryTests/testCrashChild",
                             Bundle(for: JournalCrashRecoveryTests.self).bundleURL.path]
        var environment = ProcessInfo.processInfo.environment
        environment["CORTEXA_TEST_CRASH_ROOT"] = root.path
        environment["CORTEXA_TEST_CRASH_JOB"] = jobID.uuidString
        environment["CORTEXA_TEST_CRASH_ATTEMPT"] = attemptID.uuidString
        environment["CORTEXA_TEST_CRASH_BOUNDARY"] = "delivery"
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

        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, SIGKILL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("crash-ready").path))

        let reopenedRepository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let activeRevision = try XCTUnwrap(reopenedRepository.resultRevisions(jobID: jobID).first(where: \.isActive))
        XCTAssertEqual(activeRevision.deliveryStatus, .pending)
        XCTAssertEqual(activeRevision.transcript, "possibly delivered transcript")

        let runtime = DictationRuntime(storageRootDirectory: root)
        let recoverable = try XCTUnwrap(
            makeJobPersistenceAdapter(for: runtime).loadRecoverableDictations().first)
        XCTAssertEqual(recoverable.id, jobID)
        XCTAssertTrue(recoverable.canReprocessText)
        XCTAssertFalse(recoverable.hasConfirmedAudio)
    }

    func testCompletedTranscriptWithoutAudioRemainsAvailableForTextReprocessing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("text-only-reprocess-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1, pipelineVersion: 1, modelProviderID: "local",
            modelID: "whisper-small", modelRevision: nil, languageCode: "de",
            translationEnabled: false, preprocessingVersion: 1,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: false, silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false, noiseSuppressionLevel: 0),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: "quality", effectiveThreadCount: 4,
                effectiveBeamSize: 1, effectiveChunkMilliseconds: 500,
                maximumRecordingDurationSeconds: nil),
            aiProviderID: nil, aiModelID: nil,
            snippetRules: [SnapshotSnippetRule(
                id: UUID(), trigger: "saved text", replacement: "processed text",
                caseSensitive: false, localeIdentifier: "en_US")],
            dictionaryTerms: [],
            aiOptions: SnapshotAIOptions(
                enabled: false, applyDuringLiveInsertion: false, applyToFinalResult: false,
                revisionGoal: "cleanup", formattingMode: "asSpoken", writingStyle: "none",
                salutation: "none", cleanupEnabled: false, cleanupIntensity: 0,
                toneAdjustmentEnabled: false, salutationAdjustmentEnabled: false,
                formatAdaptationEnabled: false),
            asrPrompt: nil)
        let attemptID = UUID()
        try repository.createJobAndAttempt(
            job: DictationJob(
                id: jobID, createdAt: createdAt, updatedAt: createdAt,
                state: .completed, activeResultRevisionID: nil),
            attempt: DictationProcessingAttempt(
                id: attemptID, jobID: jobID, pipeline: .finalize, state: .succeeded,
                configuration: snapshot, createdAt: createdAt, updatedAt: createdAt,
                checkpointStage: DictationProcessingCheckpointStage.complete.rawValue,
                checkpointOffset: 16_000,
                failureMessage: nil))
        _ = try repository.appendResultRevision(
            jobID: jobID, attemptID: attemptID, transcript: "saved text", createdAt: createdAt)

        let runtime = DictationRuntime(storageRootDirectory: root)
        let recoveredTranscript = expectation(description: "Reprocessing publishes a history-only result")
        runtime.onFinalTranscript = { event in
            XCTAssertEqual(event.text, "processed text")
            XCTAssertEqual(event.deliveryOutcome, .historyOnlyNoTarget)
            recoveredTranscript.fulfill()
        }
        let recoverable = try makeJobPersistenceAdapter(for: runtime).loadRecoverableDictations()

        XCTAssertEqual(recoverable.map(\.id), [jobID])
        XCTAssertFalse(try XCTUnwrap(recoverable.first).hasConfirmedAudio)
        XCTAssertTrue(try XCTUnwrap(recoverable.first).canReprocessText)

        try await runtime.makeReprocessingController().reprocessDictation(jobID: jobID)
        await fulfillment(of: [recoveredTranscript], timeout: 2)
        let revisions = try repository.resultRevisions(jobID: jobID)
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "saved text")
        XCTAssertEqual(revisions.last?.transcript, "processed text")
        XCTAssertEqual(try repository.job(id: jobID).state, .completed)
    }

    func testASRCheckpointResumesTextPipelineWithoutAudioOrRepeatingRecognition() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("asr-checkpoint-resume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        let jobID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(
                id: jobID, createdAt: createdAt, transcript: "Older saved result",
                languageCode: "de", mode: "finalize")
        ])
        let sourceAttempt = try XCTUnwrap(repository.listAttempts(jobID: jobID).first)
        let sourceConfiguration = sourceAttempt.configuration
        let validConfiguration = DictationConfigurationSnapshot(
            snapshotSchemaVersion: sourceConfiguration.snapshotSchemaVersion,
            pipelineVersion: 1,
            modelProviderID: sourceConfiguration.modelProviderID,
            modelID: sourceConfiguration.modelID,
            modelRevision: sourceConfiguration.modelRevision,
            languageCode: sourceConfiguration.languageCode,
            translationEnabled: sourceConfiguration.translationEnabled,
            preprocessingVersion: sourceConfiguration.preprocessingVersion,
            audioProcessing: sourceConfiguration.audioProcessing,
            asrOptions: sourceConfiguration.asrOptions,
            aiProviderID: sourceConfiguration.aiProviderID,
            aiModelID: sourceConfiguration.aiModelID,
            snippetRules: sourceConfiguration.snippetRules,
            dictionaryTerms: sourceConfiguration.dictionaryTerms,
            aiOptions: SnapshotAIOptions(
                enabled: false, applyDuringLiveInsertion: false, applyToFinalResult: false,
                revisionGoal: "cleanup", formattingMode: "asSpoken", writingStyle: "none",
                salutation: "none", cleanupEnabled: false, cleanupIntensity: 0,
                toneAdjustmentEnabled: false, salutationAdjustmentEnabled: false,
                formatAdaptationEnabled: false),
            asrPrompt: sourceConfiguration.asrPrompt)
        let checkpointAttempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .finalize, state: .running,
            configuration: validConfiguration, createdAt: createdAt, updatedAt: createdAt,
            checkpointStage: DictationProcessingCheckpointStage.audioReady.rawValue,
            checkpointOffset: 0, failureMessage: nil)
        try repository.beginAttempt(checkpointAttempt, updatedAt: createdAt)
        try repository.saveASRCheckpoint(
            attemptID: checkpointAttempt.id,
            transcript: "Checkpoint recognition result",
            recognizedLanguageCode: "de-AT",
            updatedAt: createdAt.addingTimeInterval(1))
        try repository.transitionJobAndAttempt(
            jobID: jobID, attemptID: checkpointAttempt.id, jobState: .interrupted,
            attemptState: .interrupted, checkpointStage: nil, failureMessage: nil,
            updatedAt: createdAt.addingTimeInterval(2))

        let runtime = DictationRuntime(storageRootDirectory: root)
        let publishedResult = expectation(description: "The stored ASR result resumes through final text processing")
        runtime.onFinalTranscript = { event in
            XCTAssertEqual(event.text, "Checkpoint recognition result")
            XCTAssertEqual(event.languageCode, "de-AT")
            XCTAssertEqual(event.deliveryOutcome, .historyOnlyNoTarget)
            publishedResult.fulfill()
        }

        let recoverable = try XCTUnwrap(makeJobPersistenceAdapter(for: runtime).loadRecoverableDictations().first)
        XCTAssertEqual(recoverable.id, jobID)
        XCTAssertFalse(recoverable.hasConfirmedAudio)
        XCTAssertTrue(recoverable.canResumeTextProcessing)

        try await runtime.makeReprocessingController().reprocessDictation(jobID: jobID)
        await fulfillment(of: [publishedResult], timeout: 2)

        let revisions = try repository.resultRevisions(jobID: jobID)
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "Older saved result")
        XCTAssertEqual(revisions.last?.transcript, "Checkpoint recognition result")
        let completedAttempt = try repository.attempt(id: checkpointAttempt.id)
        XCTAssertEqual(completedAttempt.asrTranscript, "Checkpoint recognition result")
        let resumeAttempt = try XCTUnwrap(repository.listAttempts(jobID: jobID).max(by: { $0.createdAt < $1.createdAt }))
        XCTAssertNil(resumeAttempt.asrTranscript)
        XCTAssertEqual(resumeAttempt.state, .succeeded)
    }

    func testReprocessingCheckpointSurvivesRestartBeforeRunner() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let repository = try SQLiteDictationJobRepository(databaseURL: url)
        let jobID = UUID()
        let now = Date()
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(id: jobID, createdAt: now, transcript: "Previous result", languageCode: "de", mode: "finalize")
        ])
        let source = try XCTUnwrap(repository.listAttempts(jobID: jobID).first)
        let checkpointTime = now.addingTimeInterval(10)
        let checkpoint = DictationProcessingAttempt(id: UUID(), jobID: jobID, pipeline: .finalize,
            state: .running, configuration: source.configuration, createdAt: checkpointTime, updatedAt: checkpointTime,
            checkpointStage: nil, checkpointOffset: 0, failureMessage: nil)
        try repository.beginAttempt(checkpoint, updatedAt: checkpointTime)
        try repository.saveASRCheckpoint(attemptID: checkpoint.id, transcript: "Saved recognition",
            recognizedLanguageCode: "de-AT", updatedAt: checkpointTime)
        try repository.transitionJobAndAttempt(jobID: jobID, attemptID: checkpoint.id,
            jobState: .interrupted, attemptState: .interrupted, checkpointStage: nil,
            failureMessage: nil, updatedAt: checkpointTime)
        let provider = SQLiteDictationJobRepositoryProvider(databaseURL: url)
        let artifacts = AudioJournalArtifactStore(directoryURL: AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root))
        let maintenance = SQLiteDictationJobMaintenanceStore(repositoryProvider: provider,
            audioArtifacts: artifacts, historyFileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: root))
        let store = DurableDictationJobCoordinator(repositoryProvider: provider, maintenanceStore: maintenance,
            audioJournalArtifactStore: artifacts, audioProcessingQueue: AudioProcessingQueue(
                label: "test.recovery.checkpoint", qos: .userInitiated))
        let boundary = StopAfterBeginningReprocessing(store: store)
        let coordinator = DictationReprocessingCoordinator(jobStore: boundary, audioArtifacts: artifacts,
            speechModelArtifactLocator: SpeechModelArtifactLocator(), finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService() }, publishFinalTranscript: { _ in },
            publishDiagnostic: { _ in }, publishProcessingOutcome: { _ in },
            injectedOperation: nil, audioTranscriptionOperation: nil)
        let task = try XCTUnwrap(coordinator.start(jobID: jobID))
        do {
            try await coordinator.waitForCompletion(of: task)
            XCTFail("Expected interruption before runner")
        } catch is StopAfterBeginningReprocessing.Interrupted {}
        let reopened = try SQLiteDictationJobRepository(databaseURL: url)
        let restored = try XCTUnwrap(reopened.listAttempts(jobID: jobID).first(where: { $0.pipeline == .reprocess }))
        XCTAssertEqual(restored.asrTranscript, "Saved recognition")
        XCTAssertEqual(restored.recognizedLanguageCode, "de-AT")
    }

    func testProcessDeathAroundCheckpointRecoversOnlyConfirmedAudio() async throws {
        for boundary in ["before", "after", "asr"] {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("journal-crash-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
            let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
            try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            let jobID = UUID()
            let attemptID = UUID()
            let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
            let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
            let sourceAttempt = DictationProcessingAttempt(
                id: UUID(), jobID: jobID, pipeline: .finalize, state: .succeeded,
                configuration: makeReprocessingSnapshot(), createdAt: timestamp,
                updatedAt: timestamp,
                checkpointStage: DictationProcessingCheckpointStage.complete.rawValue,
                checkpointOffset: 4, failureMessage: nil)
            try repository.createJobAndAttempt(
                job: DictationJob(
                    id: jobID, createdAt: timestamp, updatedAt: timestamp,
                    state: .completed, activeResultRevisionID: nil),
                attempt: sourceAttempt)
            _ = try repository.appendResultRevision(
                jobID: jobID, attemptID: sourceAttempt.id,
                transcript: "saved result", createdAt: timestamp)
            let attempt = DictationProcessingAttempt(
                id: attemptID, jobID: jobID, pipeline: .reprocess, state: .running,
                configuration: sourceAttempt.configuration, createdAt: Date(), updatedAt: Date(),
                checkpointStage: DictationProcessingCheckpointStage.audio.rawValue,
                checkpointOffset: 0, failureMessage: nil)
            try repository.beginAttempt(attempt, updatedAt: Date())

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["xctest", "-XCTest",
                                 "AppShellSupportTests.JournalCrashRecoveryTests/testCrashChild",
                                 Bundle(for: JournalCrashRecoveryTests.self).bundleURL.path]
            var environment = ProcessInfo.processInfo.environment
            environment["CORTEXA_TEST_CRASH_ROOT"] = root.path
            environment["CORTEXA_TEST_CRASH_JOB"] = jobID.uuidString
            environment["CORTEXA_TEST_CRASH_ATTEMPT"] = attemptID.uuidString
            environment["CORTEXA_TEST_CRASH_BOUNDARY"] = boundary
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
            XCTAssertEqual(process.terminationReason, .uncaughtSignal)
            XCTAssertEqual(process.terminationStatus, SIGKILL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("crash-ready").path))

            let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
            let runtime = DictationRuntime(storageRootDirectory: root)
            if boundary == "asr" {
                let recoveredAttempt = try repository.attempt(id: attemptID)
                XCTAssertEqual(recoveredAttempt.checkpointOffset, 0)
                XCTAssertEqual(recoveredAttempt.asrTranscript, "durably recognized")
                XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
            } else {
                let expectedOffset: Int64 = boundary == "before" ? 2 : 4
                XCTAssertEqual(try repository.attempt(id: attemptID).checkpointOffset, expectedOffset)
                XCTAssertEqual(try Data(contentsOf: audioURL).count, 16)
                let rawJournalSamples: [Float] = [0.25, -0.5, 0.75, -1]
                let rawJournalBits = rawJournalSamples.map { $0.bitPattern.littleEndian }
                XCTAssertEqual(
                    try Data(contentsOf: audioURL),
                    rawJournalBits.withUnsafeBytes { Data($0) },
                    "The crash fixture must retain the unconfirmed audio tail.")
            }
            XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).markOrphanedJobsInterrupted(), [jobID])
            XCTAssertEqual(try repository.attempt(id: attemptID).state, .interrupted)
            XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries().map(\.text), ["saved result"])
            if boundary == "asr" {
                XCTAssertTrue(try XCTUnwrap(makeJobPersistenceAdapter(for: runtime).loadRecoverableDictations().first).canResumeTextProcessing)
            }

            let recoverable = try XCTUnwrap(
                makeJobPersistenceAdapter(for: runtime)
                    .loadRecoverableDictations().first(where: { $0.id == jobID }))
            if boundary != "asr" {
                XCTAssertEqual(recoverable.confirmedSampleCount, boundary == "before" ? 2 : 4)
                XCTAssertTrue(recoverable.hasConfirmedAudio)
            }
            let recoveredTranscript = boundary == "asr"
                ? "durably recognized"
                : "recovered-\(boundary)"
            let recoveredCoordinator = makeReprocessingCoordinator(
                root: root,
                transcription: { _, wavURL in
                    XCTAssertNotEqual(boundary, "asr", "An ASR-complete checkpoint must skip recognition.")
                    let wav = try Data(contentsOf: wavURL)
                    let expectedSamples: [Float] = boundary == "before"
                        ? [0.25, -0.5]
                        : [0.25, -0.5, 0.75, -1]
                    let expectedPayload = expectedSamples.map {
                        min(0.95, max(-0.95, $0)).bitPattern.littleEndian
                    }
                    XCTAssertGreaterThanOrEqual(wav.count, 44)
                    let actualAudioPayload = Array(wav.dropFirst(44))
                    let expectedAudioPayload = expectedPayload.withUnsafeBytes { Array($0) }
                    XCTAssertEqual(
                        actualAudioPayload,
                        expectedAudioPayload,
                        "Boundary \(boundary): actual \(actualAudioPayload), expected \(expectedAudioPayload).")
                    return FinalTranscript(text: recoveredTranscript, segments: [], language: "de")
                })
            let reprocessTask = try XCTUnwrap(recoveredCoordinator.start(jobID: jobID))
            try await recoveredCoordinator.waitForCompletion(of: reprocessTask)

            let revisions = try repository.resultRevisions(jobID: jobID)
            XCTAssertEqual(revisions.count, 2)
            XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "saved result")
            XCTAssertEqual(revisions.last?.transcript, recoveredTranscript)
            XCTAssertEqual(try repository.job(id: jobID).state, .completed)
        }
    }

    private func makeReprocessingCoordinator(
        root: URL,
        transcription: @escaping DictationReprocessingCoordinator.AudioTranscriptionOperation
    ) -> DictationReprocessingCoordinator {
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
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
                label: "cortexa.test.journal-crash-reprocess",
                qos: .userInitiated))
        return DictationReprocessingCoordinator(
            jobStore: jobStore,
            audioArtifacts: jobStore.audioJournalArtifactStore,
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            finalTextProcessing: FinalTextPipeline(),
            aiServiceProvider: { AIProcessingService() },
            publishFinalTranscript: { _ in },
            publishDiagnostic: { _ in },
            publishProcessingOutcome: { _ in },
            injectedOperation: nil,
            audioTranscriptionOperation: transcription)
    }

    private func makeReprocessingSnapshot() -> DictationConfigurationSnapshot {
        DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1, pipelineVersion: 1,
            modelProviderID: "local", modelID: "whisper-small", modelRevision: nil,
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

    func testCrashChild() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rootPath = environment["CORTEXA_TEST_CRASH_ROOT"],
              let jobID = environment["CORTEXA_TEST_CRASH_JOB"].flatMap(UUID.init(uuidString:)),
              let attemptID = environment["CORTEXA_TEST_CRASH_ATTEMPT"].flatMap(UUID.init(uuidString:)),
              let boundary = environment["CORTEXA_TEST_CRASH_BOUNDARY"]
        else { return }
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        if boundary == "delivery" {
            _ = try repository.appendPendingDeliveryResultRevision(
                jobID: jobID,
                attemptID: attemptID,
                transcript: "possibly delivered transcript",
                createdAt: Date())
            try Data("ready".utf8).write(to: root.appendingPathComponent("crash-ready"), options: .atomic)
            kill(getpid(), SIGKILL)
            XCTFail("The child should be terminated after the pending delivery commit.")
            return
        }
        if boundary == "asr" {
            try repository.saveASRCheckpoint(
                attemptID: attemptID,
                transcript: "durably recognized",
                recognizedLanguageCode: "de-AT",
                updatedAt: Date())
            try Data("ready".utf8).write(to: root.appendingPathComponent("crash-ready"), options: .atomic)
            kill(getpid(), SIGKILL)
            XCTFail("The child should be terminated after the ASR checkpoint.")
            return
        }
        let audioURL = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
            .appendingPathComponent("\(jobID.uuidString).f32")
        let writer = try PCMJournalWriter(
            fileURL: audioURL, confirmedSampleOffset: 0, maximumPendingSamples: 16,
            checkpointHandler: { checkpoint in
                if checkpoint.sampleOffset != 4 || boundary == "after" {
                    try repository.updateAudioCheckpoint(
                        attemptID: attemptID, sampleOffset: checkpoint.sampleOffset, updatedAt: Date())
                }
                if checkpoint.sampleOffset == 4 {
                    try Data("ready".utf8).write(to: root.appendingPathComponent("crash-ready"), options: .atomic)
                    kill(getpid(), SIGKILL)
                }
            }, failureHandler: { _ in })
        try writer.enqueue(samples: [0.25, -0.5])
        try writer.enqueue(samples: [0.75, -1])
        try await writer.finish()
        XCTFail("The child should be terminated at the checkpoint boundary.")
    }
}

private final class StopAfterBeginningReprocessing: DictationReprocessingJobStoring {
    struct Interrupted: Error {}
    let store: DurableDictationJobCoordinator
    init(store: DurableDictationJobCoordinator) { self.store = store }
    func loadReprocessingSnapshot(jobID: UUID) throws -> (job: DictationJob, sourceAttempt: DictationProcessingAttempt, activeResult: DictationResultRevision?, boundResult: DictationResultRevision?) {
        try store.loadReprocessingSnapshot(jobID: jobID)
    }
    func beginReprocessingAttempt(_ attempt: DictationProcessingAttempt, updatedAt: Date) throws {
        try store.beginReprocessingAttempt(attempt, updatedAt: updatedAt)
        throw Interrupted()
    }
    func saveReprocessingASRCheckpoint(attemptID: UUID, transcript: String, recognizedLanguageCode: String?, updatedAt: Date) throws {
        try store.saveReprocessingASRCheckpoint(attemptID: attemptID, transcript: transcript, recognizedLanguageCode: recognizedLanguageCode, updatedAt: updatedAt)
    }
    func appendReprocessingResult(jobID: UUID, attemptID: UUID, transcript: String, createdAt: Date) throws -> UUID {
        try store.appendReprocessingResult(jobID: jobID, attemptID: attemptID, transcript: transcript, createdAt: createdAt)
    }
    func recordReprocessingFailure(job: DictationJob, attemptID: UUID, wasCancelled: Bool, failureMessage: String?, updatedAt: Date) throws {
        try store.recordReprocessingFailure(job: job, attemptID: attemptID, wasCancelled: wasCancelled, failureMessage: failureMessage, updatedAt: updatedAt)
    }
    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        store.applyAudioRetention(jobID: jobID, onFailure: onFailure)
    }
}
