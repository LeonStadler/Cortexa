import AudioCore
import Darwin
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class JournalCrashRecoveryTests: XCTestCase {
    func testProcessDeathAroundCheckpointRecoversOnlyConfirmedAudio() async throws {
        for boundary in ["before", "after"] {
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
                checkpointStage: "audio", checkpointOffset: 0, failureMessage: nil)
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

            let expectedOffset: Int64 = boundary == "before" ? 2 : 4
            XCTAssertEqual(try repository.attempt(id: attemptID).checkpointOffset, expectedOffset)
            let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
            XCTAssertEqual(try Data(contentsOf: audioURL).count, 16)
            let writer = try PCMJournalWriter(
                fileURL: audioURL, confirmedSampleOffset: expectedOffset,
                maximumPendingSamples: 16, checkpointHandler: { _ in }, failureHandler: { _ in })
            try await writer.finish()
            let expectedSamples: [Float] = boundary == "before" ? [0.25, -0.5] : [0.25, -0.5, 0.75, -1]
            let expectedBits = expectedSamples.map { $0.bitPattern.littleEndian }
            XCTAssertEqual(try Data(contentsOf: audioURL), expectedBits.withUnsafeBytes { Data($0) })

            let runtime = DictationRuntime(storageRootDirectory: root)
            XCTAssertEqual(try runtime.markOrphanedJobsInterrupted(), [jobID])
            XCTAssertEqual(try repository.attempt(id: attemptID).state, .interrupted)
            XCTAssertEqual(try runtime.loadCompletedHistoryEntries().map(\.text), ["saved result"])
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
