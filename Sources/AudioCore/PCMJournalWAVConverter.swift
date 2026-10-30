import Foundation

public enum PCMJournalWAVConverter {
    private static let sampleRate: UInt32 = 16_000
    private static let bytesPerSample = 2
    private static let chunkSampleCount = 1_024

    /// Converts only the metadata-confirmed Float32 prefix into bounded PCM16 WAV chunks.
    public static func convert(
        journalURL: URL,
        sampleCount: Int64,
        destinationURL: URL,
        audioConfiguration: AudioProcessingConfiguration
    ) throws {
        guard sampleCount > 0 else {
            throw PCMJournalWAVConversionError.invalidSampleCount(sampleCount)
        }
        let dataBytes = sampleCount.multipliedReportingOverflow(by: Int64(bytesPerSample))
        guard !dataBytes.overflow, dataBytes.partialValue <= Int64(UInt32.max) - 36 else {
            throw PCMJournalWAVConversionError.audioTooLarge(sampleCount)
        }
        let journalByteCount = sampleCount.multipliedReportingOverflow(by: Int64(MemoryLayout<Float>.size))
        guard !journalByteCount.overflow else {
            throw PCMJournalWAVConversionError.audioTooLarge(sampleCount)
        }

        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: journalURL)
            let fileSize = try input.seekToEnd()
            guard fileSize >= UInt64(journalByteCount.partialValue) else {
                try input.close()
                throw PCMJournalWAVConversionError.journalShorterThanCheckpoint(
                    expectedBytes: journalByteCount.partialValue,
                    actualBytes: Int64(fileSize))
            }
            try input.seek(toOffset: 0)
        } catch let error as PCMJournalWAVConversionError {
            throw error
        } catch {
            throw PCMJournalWAVConversionError.fileOperation(
                operation: "open journal",
                message: error.localizedDescription)
        }
        defer { try? input.close() }

        guard FileManager.default.createFile(
            atPath: destinationURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]) else {
            throw PCMJournalWAVConversionError.fileOperation(
                operation: "create WAV",
                message: "Could not create \(destinationURL.lastPathComponent).")
        }

        do {
            let output = try FileHandle(forWritingTo: destinationURL)
            defer { try? output.close() }
            try output.write(contentsOf: header(dataByteCount: 0))

            var remaining = sampleCount
            var preprocessor = AudioPreprocessor()
            var processedSampleCount: UInt64 = 0
            while remaining > 0 {
                let samplesToRead = Int(min(Int64(chunkSampleCount), remaining))
                let bytesToRead = samplesToRead * MemoryLayout<Float>.size
                guard let inputData = try input.read(upToCount: bytesToRead),
                      inputData.count == bytesToRead else {
                    throw PCMJournalWAVConversionError.journalShorterThanCheckpoint(
                        expectedBytes: journalByteCount.partialValue,
                        actualBytes: Int64(try input.offset()))
                }
                let samples = floatSamples(fromLittleEndianFloat32: inputData)
                if let processed = preprocessor.process(samples, configuration: audioConfiguration),
                    !processed.wasSilenceSuppressed
                {
                    let pcmData = pcm16Data(from: processed.samples)
                    processedSampleCount += UInt64(processed.samples.count)
                    guard processedSampleCount <= UInt64((UInt32.max - 36) / UInt32(bytesPerSample)) else {
                        throw PCMJournalWAVConversionError.audioTooLarge(sampleCount)
                    }
                    try output.write(contentsOf: pcmData)
                }
                remaining -= Int64(samplesToRead)
            }
            let processedByteCount = UInt32(processedSampleCount * UInt64(bytesPerSample))
            try output.seek(toOffset: 0)
            try output.write(contentsOf: header(dataByteCount: processedByteCount))
            try output.synchronize()
        } catch let error as PCMJournalWAVConversionError {
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw PCMJournalWAVConversionError.fileOperation(
                operation: "write WAV",
                message: error.localizedDescription)
        }
    }

    private static func header(dataByteCount: UInt32) -> Data {
        var data = Data(capacity: 44)
        data.append(contentsOf: "RIFF".utf8)
        data.appendLE(dataByteCount + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1))
        data.appendLE(UInt16(1))
        data.appendLE(sampleRate)
        data.appendLE(sampleRate * UInt32(bytesPerSample))
        data.appendLE(UInt16(bytesPerSample))
        data.appendLE(UInt16(bytesPerSample * 8))
        data.append(contentsOf: "data".utf8)
        data.appendLE(dataByteCount)
        return data
    }

    private static func floatSamples(fromLittleEndianFloat32 data: Data) -> [Float] {
        var samples: [Float] = []
        samples.reserveCapacity(data.count / MemoryLayout<Float>.size)
        data.withUnsafeBytes { rawBytes in
            for offset in stride(from: 0, to: rawBytes.count, by: MemoryLayout<Float>.size) {
                let bits = UInt32(littleEndian: rawBytes.loadUnaligned(
                    fromByteOffset: offset,
                    as: UInt32.self))
                samples.append(Float(bitPattern: bits))
            }
        }
        return samples
    }

    private static func pcm16Data(from samples: [Float]) -> Data {
        var result = Data(capacity: samples.count * bytesPerSample)
        for sample in samples {
            let bounded = min(1, max(-1, sample.isFinite ? sample : 0))
            var encoded = Int16(bounded * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: &encoded) { result.append(contentsOf: $0) }
        }
        return result
    }
}

public enum PCMJournalWAVConversionError: Error, LocalizedError, Equatable, Sendable {
    case invalidSampleCount(Int64)
    case audioTooLarge(Int64)
    case journalShorterThanCheckpoint(expectedBytes: Int64, actualBytes: Int64)
    case fileOperation(operation: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidSampleCount(let sampleCount):
            return "The audio journal checkpoint has an invalid sample count: \(sampleCount)."
        case .audioTooLarge(let sampleCount):
            return "The confirmed audio journal is too large for a WAV file: \(sampleCount) samples."
        case .journalShorterThanCheckpoint(let expectedBytes, let actualBytes):
            return "The audio journal is shorter than its checkpoint (expected \(expectedBytes) bytes, found \(actualBytes))."
        case .fileOperation(let operation, let message):
            return "Audio journal WAV conversion failed during \(operation): \(message)"
        }
    }
}

private extension Data {
    mutating func appendLE<Value: FixedWidthInteger>(_ value: Value) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
