#if canImport(XCTest)
import Foundation
import XCTest
@testable import ASRCore

final class WhisperCppEngineLifecycleTests: XCTestCase {
    func testBoundedAudioWindowKeepsLatestSamplesAcrossWraps() {
        var window = BoundedAudioWindow(capacity: 4)
        [Float(1), 2, 3].withUnsafeBufferPointer { window.append($0) }
        XCTAssertEqual(window.snapshot(), [1, 2, 3])
        [Float(4), 5, 6].withUnsafeBufferPointer { window.append($0) }
        XCTAssertEqual(window.count, 4)
        XCTAssertEqual(window.snapshot(), [3, 4, 5, 6])
        [Float(7), 8, 9, 10, 11].withUnsafeBufferPointer { window.append($0) }
        XCTAssertEqual(window.snapshot(), [8, 9, 10, 11])
    }

    func testFileBackedStreamingBoundsLiveAudioAndPreservesDurationLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("whisper-bounded-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cli = root.appendingPathComponent("whisper-cli")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let model = root.appendingPathComponent("model.bin")
        try Data([0]).write(to: model)
        let engine = WhisperCppEngine(cliPath: cli)
        try await engine.prepare(modelAt: model, config: ASRConfig(
            languageHint: "de", modelID: "model.bin", backend: .whisperCpp,
            maximumRecordingDurationSeconds: 80, latencyProfile: .streaming,
            chunkMilliseconds: 3_600_000))
        let adapter: any SpeechRecognitionEngine = engine
        try adapter.startStreamingForFileTranscription()
        let second = [Float](repeating: 0.25, count: 16_000)
        for _ in 0..<70 {
            try second.withUnsafeBufferPointer { try engine.pushAudioPCM16kMono($0.baseAddress!, frameCount: $0.count) }
        }
        XCTAssertEqual(engine.bufferedAudioSampleCount, 45 * 16_000)
        await XCTAssertThrowsErrorAsync(try await engine.stopStreaming()) { error in
            guard case ASREngineError.fileTranscriptionRequired = error else { return XCTFail("Unexpected: \(error)") }
        }
        for _ in 0..<10 {
            try second.withUnsafeBufferPointer { try engine.pushAudioPCM16kMono($0.baseAddress!, frameCount: $0.count) }
        }
        XCTAssertThrowsError(try second.withUnsafeBufferPointer {
            try engine.pushAudioPCM16kMono($0.baseAddress!, frameCount: $0.count)
        }) { error in
            guard case ASREngineError.recordingDurationExceeded(seconds: 80) = error else { return XCTFail("Unexpected: \(error)") }
        }
        engine.resetStreaming()
        XCTAssertEqual(engine.bufferedAudioSampleCount, 0)
        try adapter.startStreaming()
        for _ in 0..<50 {
            try second.withUnsafeBufferPointer { try adapter.pushAudioPCM16kMono($0.baseAddress!, frameCount: $0.count) }
        }
        XCTAssertEqual(engine.bufferedAudioSampleCount, 50 * 16_000)
        try await adapter.finishStreamingForFileTranscription()
        XCTAssertEqual(engine.bufferedAudioSampleCount, 0)
    }
    func testPreparationRequiresModelAndReleaseClearsIt() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("whisper_engine_release_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)
        let engine: any SpeechRecognitionEngine = WhisperCppEngine(nemoSpeechCLIPath: cliURL)

        let config = ASRConfig(
            languageHint: "auto",
            modelID: "parakeet.gguf",
            backend: .nemoSpeech,
            latencyProfile: .quality
        )
        do {
            try await engine.prepare(modelAt: root.appendingPathComponent("missing.gguf"), config: config)
            XCTFail("Preparation should fail when the model is missing.")
        } catch {
            guard case ASREngineError.backendUnavailable = error else {
                return XCTFail("Expected backendUnavailable, got \(error)")
            }
        }

        try await engine.prepare(modelAt: modelURL, config: config)
        engine.releaseResources()

        do {
            _ = try await engine.stopStreaming()
            XCTFail("Streaming should fail after resources are released.")
        } catch {
            guard case ASREngineError.engineNotRunning = error else {
                return XCTFail("Expected engineNotRunning after release, got \(error)")
            }
        }
    }

    func testPushAudioFailsInsteadOfTruncatingPastModelRecordingLimit() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("parakeet_recording_limit_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)

        let engine = WhisperCppEngine(nemoSpeechCLIPath: cliURL)
        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(
                languageHint: "auto",
                modelID: "parakeet.gguf",
                backend: .nemoSpeech,
                maximumRecordingDurationSeconds: 1,
                latencyProfile: .quality
            )
        )
        try engine.startStreaming()

        let samples = [Float](repeating: 0, count: 16_001)
        XCTAssertThrowsError(try samples.withUnsafeBufferPointer { buffer in
            try engine.pushAudioPCM16kMono(buffer.baseAddress!, frameCount: buffer.count)
        }) { error in
            guard case ASREngineError.recordingDurationExceeded(seconds: 1) = error else {
                return XCTFail("Expected explicit recording-duration error, got \(error)")
            }
        }
    }

    func testResetStreamingClearsActiveSessionAndAllowsRestart() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("whisper_engine_lifecycle_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let cliURL = root.appendingPathComponent("whisper-cli")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)

        #if os(macOS)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        #endif

        let modelURL = root.appendingPathComponent("ggml-base.bin")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)

        let engine = WhisperCppEngine(cliPath: cliURL)
        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(
                languageHint: "de",
                modelID: "ggml-base.bin",
                backend: .whisperCpp,
                latencyProfile: .streaming
            )
        )

        try engine.startStreaming()
        engine.resetStreaming()

        await XCTAssertThrowsErrorAsync(try await engine.stopStreaming()) { error in
            guard case ASREngineError.engineNotRunning = error else {
                return XCTFail("Expected engineNotRunning, got \(error)")
            }
        }

        XCTAssertNoThrow(try engine.startStreaming())
        engine.resetStreaming()
    }

    func testFinishStreamingForFileTranscriptionClearsLiveSessionAndKeepsModel() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("whisper_engine_file_finalize_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let cliURL = root.appendingPathComponent("whisper-cli")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        #if os(macOS)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        #endif
        let modelURL = root.appendingPathComponent("ggml-base.bin")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)
        let engine = WhisperCppEngine(cliPath: cliURL)
        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(
                languageHint: "de",
                modelID: "ggml-base.bin",
                backend: .whisperCpp,
                latencyProfile: .streaming))

        try engine.startStreaming()
        try await engine.finishStreamingForFileTranscription()

        await XCTAssertThrowsErrorAsync(try await engine.stopStreaming()) { error in
            guard case ASREngineError.engineNotRunning = error else {
                return XCTFail("Expected file finalization to end the live session, got \(error)")
            }
        }
        XCTAssertNoThrow(try engine.startStreaming())
        engine.resetStreaming()
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ errorHandler: (Error) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error to be thrown", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
#endif
