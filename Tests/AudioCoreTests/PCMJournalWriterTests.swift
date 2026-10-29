import Foundation
import XCTest
@testable import AudioCore

final class PCMJournalWriterTests: XCTestCase {
    func testWritesDurableFloatSamplesAndReopensAtConfirmedOffset() async throws {
        let fileURL = try temporaryFileURL()
        let callbacks = CallbackRecorder()
        let writer = try PCMJournalWriter(
            fileURL: fileURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: 16_000,
            checkpointHandler: { callbacks.record($0) },
            failureHandler: { callbacks.record($0) }
        )

        try writer.enqueue(samples: [0.25, -0.5])
        try await writer.finish()

        XCTAssertEqual(callbacks.checkpoints, [PCMJournalCheckpoint(sampleOffset: 2)])
        XCTAssertTrue(callbacks.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fileURL), littleEndianData([0.25, -0.5]))
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? Int,
            0o600)

        let appendHandle = try FileHandle(forWritingTo: fileURL)
        try appendHandle.seekToEnd()
        try appendHandle.write(contentsOf: Data([0, 0, 0, 0]))
        try appendHandle.close()

        let resumed = try PCMJournalWriter(
            fileURL: fileURL,
            confirmedSampleOffset: 1,
            maximumPendingSamples: 16_000,
            checkpointHandler: { callbacks.record($0) },
            failureHandler: { callbacks.record($0) }
        )
        try await resumed.finish()

        XCTAssertEqual(try Data(contentsOf: fileURL), littleEndianData([0.25]))
    }

    func testOverflowIsReturnedAndCheckpointFailureCannotConfirmAudio() async throws {
        let overflowURL = try temporaryFileURL()
        let overflowWriter = try PCMJournalWriter(
            fileURL: overflowURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: 1,
            checkpointHandler: { _ in },
            failureHandler: { _ in }
        )
        XCTAssertThrowsError(try overflowWriter.enqueue(samples: [0.1, 0.2])) { error in
            XCTAssertEqual(
                error as? PCMJournalWriterError,
                .bufferOverflow(maximumPendingSamples: 1, requestedSamples: 2))
        }
        XCTAssertThrowsError(try overflowWriter.enqueue(samples: [0.3]))
        do {
            try await overflowWriter.finish()
            XCTFail("finish must report latched queue overflow")
        } catch {
            XCTAssertEqual(
                error as? PCMJournalWriterError,
                .bufferOverflow(maximumPendingSamples: 1, requestedSamples: 2))
        }

        let failureURL = try temporaryFileURL()
        let failed = expectation(description: "checkpoint failure is surfaced")
        let writer = try PCMJournalWriter(
            fileURL: failureURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: 16_000,
            checkpointHandler: { _ in throw CheckpointError.persistFailed },
            failureHandler: { error in
                XCTAssertEqual(error, .checkpointPersistenceFailed("Checkpoint persistence failed."))
                failed.fulfill()
            }
        )
        try writer.enqueue(samples: [0.75])
        await fulfillment(of: [failed], timeout: 2)

        do {
            try await writer.finish()
            XCTFail("finish must report the prior checkpoint failure")
        } catch {
            XCTAssertEqual(
                error as? PCMJournalWriterError,
                .checkpointPersistenceFailed("Checkpoint persistence failed."))
        }

        let recovered = try PCMJournalWriter(
            fileURL: failureURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: 16_000,
            checkpointHandler: { _ in },
            failureHandler: { _ in }
        )
        try await recovered.finish()
        XCTAssertEqual(try Data(contentsOf: failureURL), Data())
    }

    private func temporaryFileURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PCMJournalWriterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("recording.pcm")
    }

    private func littleEndianData(_ samples: [Float]) -> Data {
        samples.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
    }
}

private final class CallbackRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCheckpoints: [PCMJournalCheckpoint] = []
    private var storedFailures: [PCMJournalWriterError] = []

    var checkpoints: [PCMJournalCheckpoint] {
        lock.lock()
        defer { lock.unlock() }
        return storedCheckpoints
    }

    var failures: [PCMJournalWriterError] {
        lock.lock()
        defer { lock.unlock() }
        return storedFailures
    }

    func record(_ checkpoint: PCMJournalCheckpoint) {
        lock.lock()
        storedCheckpoints.append(checkpoint)
        lock.unlock()
    }

    func record(_ failure: PCMJournalWriterError) {
        lock.lock()
        storedFailures.append(failure)
        lock.unlock()
    }
}

private enum CheckpointError: Error, LocalizedError {
    case persistFailed

    var errorDescription: String? {
        "Checkpoint persistence failed."
    }
}
