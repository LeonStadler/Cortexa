import AudioCore
import Darwin
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class JournalCrashRecoveryTests: XCTestCase {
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
            asrPrompt: nil, livePromptContext: nil, finalPromptContext: nil)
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
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "processed text")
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
            asrPrompt: sourceConfiguration.asrPrompt,
            livePromptContext: sourceConfiguration.livePromptContext,
            finalPromptContext: sourceConfiguration.finalPromptContext)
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
        XCTAssertEqual(revisions.first(where: \.isActive)?.transcript, "Checkpoint recognition result")
        let completedAttempt = try repository.attempt(id: checkpointAttempt.id)
        XCTAssertNil(completedAttempt.asrTranscript)
        let resumeAttempt = try XCTUnwrap(repository.listAttempts(jobID: jobID).max(by: { $0.createdAt < $1.createdAt }))
        XCTAssertNil(resumeAttempt.asrTranscript)
        XCTAssertEqual(resumeAttempt.state, .succeeded)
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
            _ = try repository.importLegacyHistory([
                LegacyTranscriptRecord(id: jobID, createdAt: timestamp, transcript: "saved result",
                                       languageCode: "de", mode: "finalize")
            ])
            let source = try XCTUnwrap(repository.listAttempts(jobID: jobID).first)
            let attempt = DictationProcessingAttempt(
                id: attemptID, jobID: jobID, pipeline: .reprocess, state: .running,
                configuration: source.configuration, createdAt: Date(), updatedAt: Date(),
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
                let writer = try PCMJournalWriter(
                    fileURL: audioURL, confirmedSampleOffset: expectedOffset,
                    maximumPendingSamples: 16, checkpointHandler: { _ in }, failureHandler: { _ in })
                try await writer.finish()
                let expectedSamples: [Float] = boundary == "before" ? [0.25, -0.5] : [0.25, -0.5, 0.75, -1]
                let expectedBits = expectedSamples.map { $0.bitPattern.littleEndian }
                XCTAssertEqual(try Data(contentsOf: audioURL), expectedBits.withUnsafeBytes { Data($0) })
            }
            XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).markOrphanedJobsInterrupted(), [jobID])
            XCTAssertEqual(try repository.attempt(id: attemptID).state, .interrupted)
            XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries().map(\.text), ["saved result"])
            if boundary == "asr" {
                XCTAssertTrue(try XCTUnwrap(makeJobPersistenceAdapter(for: runtime).loadRecoverableDictations().first).canResumeTextProcessing)
            }
        }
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
