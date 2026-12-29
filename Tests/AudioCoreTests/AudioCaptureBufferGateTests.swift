#if canImport(XCTest) && canImport(AVFoundation)
import AVFoundation
import XCTest
@testable import AudioCore

final class AudioCaptureBufferGateTests: XCTestCase {
    func testPendingAudioIsBoundedAndOverflowClosesCapture() {
        let gate = CaptureBufferGate(maximumFrames: 8)

        XCTAssertEqual(gate.reserve(frames: 5), .accepted)
        XCTAssertEqual(gate.reserve(frames: 4), .overflow)
        gate.release(frames: 5)

        XCTAssertEqual(gate.reserve(frames: 1), .closed)
    }

    func testCloseWaitsUntilTapHasSubmittedItsOwnedBuffer() {
        let gate = CaptureBufferGate(maximumFrames: 8)
        XCTAssertEqual(gate.reserve(frames: 4), .accepted)
        let stopped = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            gate.closeAndWaitForSubmissions()
            stopped.signal()
        }

        XCTAssertEqual(stopped.wait(timeout: .now() + 0.05), .timedOut)
        gate.submissionFinished()
        XCTAssertEqual(stopped.wait(timeout: .now() + 1), .success)
        gate.release(frames: 4)
    }

    func testAudioTapCopyOwnsInterleavedAndPlanarSamples() throws {
        for interleaved in [false, true] {
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: interleaved))
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
            input.frameLength = 4
            let source = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
            for index in source.indices {
                let pointer = try XCTUnwrap(source[index].mData).assumingMemoryBound(to: UInt8.self)
                for byte in 0..<Int(source[index].mDataByteSize) { pointer[byte] = UInt8(index + 17) }
            }

            let copy = try copyCapturedAudio(input)
            let copied = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for index in source.indices {
                let original = try XCTUnwrap(source[index].mData).assumingMemoryBound(to: UInt8.self)
                let stored = try XCTUnwrap(copied[index].mData).assumingMemoryBound(to: UInt8.self)
                original[0] = 0
                XCTAssertEqual(stored[0], UInt8(index + 17))
                XCTAssertEqual(copied[index].mDataByteSize, source[index].mDataByteSize)
            }
        }
    }

    func testStreamingConverterConsumesEachInputOnceAndFlushesItsTail() throws {
        let inputFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let outputFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let converter = try XCTUnwrap(AVAudioConverter(from: inputFormat, to: outputFormat))
        var outputFrames = 0
        for _ in 0..<32 {
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 1024))
            input.frameLength = 1024
            let samples = try XCTUnwrap(input.floatChannelData?.pointee)
            for index in 0..<1024 { samples[index] = 0.25 }
            let output = try convertCapturedAudio(
                input, inputFormat: inputFormat, targetFormat: outputFormat, converter: converter)
            outputFrames += Int(output.frameLength)
        }
        let tail = try drainCapturedAudio(converter: converter)
        XCTAssertFalse(tail.isEmpty)
        outputFrames += tail.count
        XCTAssertGreaterThanOrEqual(outputFrames, 10_920)
        XCTAssertLessThanOrEqual(outputFrames, 10_923)
    }

    func testUnusedConverterCanFinishWithoutSamples() throws {
        let input = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let output = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let converter = try XCTUnwrap(AVAudioConverter(from: input, to: output))

        XCTAssertTrue(try drainCapturedAudio(converter: converter).isEmpty)
    }
}
#endif
