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

    func testConcurrentAndRepeatedFinishCallsShareTheSameResult() async throws {
        let fileURL = try temporaryFileURL()
        let writer = try PCMJournalWriter(
            fileURL: fileURL,
            confirmedSampleOffset: 0,
            maximumPendingSamples: 16_000,
            checkpointHandler: { _ in },
            failureHandler: { _ in })
        try writer.enqueue(samples: [0.5, -0.5])

        async let firstFinish: Void = writer.finish()
        async let secondFinish: Void = writer.finish()
        _ = try await (firstFinish, secondFinish)
        try await writer.finish()

        XCTAssertEqual(try Data(contentsOf: fileURL), littleEndianData([0.5, -0.5]))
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

    func testWAVConverterProcessesOnlyConfirmedSamplesInBoundedPCM16Output() throws {
        let journalURL = try temporaryFileURL()
        let outputURL = journalURL.deletingLastPathComponent().appendingPathComponent("reprocess.wav")
        try littleEndianData([0.25, -0.5, 1]).write(to: journalURL)

        try PCMJournalWAVConverter.convert(
            journalURL: journalURL,
            sampleCount: 2,
            destinationURL: outputURL,
            audioConfiguration: AudioProcessingConfiguration(),
            encoding: .pcm16)

        let wav = try Data(contentsOf: outputURL)
        XCTAssertEqual(wav.count, 48)
        XCTAssertEqual(String(data: wav[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(Array(wav[40..<44]), [4, 0, 0, 0])
        XCTAssertEqual(Array(wav[44..<48]), [0xFF, 0x1F, 0x01, 0xC0])
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: outputURL.path)[.posixPermissions] as? Int,
            0o600)
    }

    func testWAVConverterRejectsJournalShorterThanConfirmedCheckpoint() throws {
        let journalURL = try temporaryFileURL()
        try littleEndianData([0.25]).write(to: journalURL)
        let outputURL = journalURL.deletingLastPathComponent().appendingPathComponent("short.wav")

        XCTAssertThrowsError(
            try PCMJournalWAVConverter.convert(
                journalURL: journalURL,
                sampleCount: 2,
                destinationURL: outputURL,
                audioConfiguration: AudioProcessingConfiguration(),
                encoding: .pcm16)) { error in
                    XCTAssertEqual(
                        error as? PCMJournalWAVConversionError,
                        .journalShorterThanCheckpoint(expectedBytes: 8, actualBytes: 4))
                }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testWAVConverterAppliesSavedAudioProcessingConfiguration() throws {
        let journalURL = try temporaryFileURL()
        let outputURL = journalURL.deletingLastPathComponent().appendingPathComponent("processed.wav")
        try littleEndianData([0.25]).write(to: journalURL)

        try PCMJournalWAVConverter.convert(
            journalURL: journalURL,
            sampleCount: 1,
            destinationURL: outputURL,
            audioConfiguration: AudioProcessingConfiguration(inputLevelCompensationEnabled: true),
            encoding: .pcm16)

        let wav = try Data(contentsOf: outputURL)
        let encoded = UInt16(wav[44]) | UInt16(wav[45]) << 8
        XCTAssertEqual(Int16(bitPattern: encoded), 10_239)
    }

    func testWAVConverterPreservesConfirmedPrefixInFloat32WAV() throws {
        let journalURL = try temporaryFileURL()
        let outputURL = journalURL.deletingLastPathComponent().appendingPathComponent("float.wav")
        try littleEndianData([0.25, -0.5, 0.75]).write(to: journalURL)

        try PCMJournalWAVConverter.convert(
            journalURL: journalURL,
            sampleCount: 2,
            destinationURL: outputURL,
            audioConfiguration: AudioProcessingConfiguration(noiseSuppressionLevel: 0),
            encoding: .float32)

        let wav = try Data(contentsOf: outputURL)
        XCTAssertEqual(wav.count, 52)
        XCTAssertEqual(String(data: wav[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(littleEndianUInt16(in: wav, at: 20), 3)
        XCTAssertEqual(littleEndianUInt16(in: wav, at: 22), 1)
        XCTAssertEqual(littleEndianUInt32(in: wav, at: 24), 16_000)
        XCTAssertEqual(littleEndianUInt32(in: wav, at: 28), 64_000)
        XCTAssertEqual(littleEndianUInt16(in: wav, at: 32), 4)
        XCTAssertEqual(littleEndianUInt16(in: wav, at: 34), 32)
        XCTAssertEqual(littleEndianUInt32(in: wav, at: 40), 8)
        XCTAssertEqual(Data(wav[44..<52]), littleEndianData([0.25, -0.5]))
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

    private func littleEndianUInt16(in data: Data, at offset: Int) -> UInt16 {
        UInt16(littleEndian: data.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
        })
    }

    private func littleEndianUInt32(in data: Data, at offset: Int) -> UInt32 {
        UInt32(littleEndian: data.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        })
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
