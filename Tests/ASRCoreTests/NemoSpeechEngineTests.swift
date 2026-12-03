@testable import ASRCore
import XCTest

final class NemoSpeechEngineTests: XCTestCase {
    func testPrepareRequiresModelAndReleaseClearsIt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nemo-engine-release-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)
        let engine = NemoSpeechEngine(cliPath: cliURL)
        let config = ASRConfig(
            languageHint: "auto",
            modelID: "parakeet.gguf",
            latencyProfile: .quality)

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
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parakeet-recording-limit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)
        let engine = NemoSpeechEngine(cliPath: cliURL)
        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(
                languageHint: "auto",
                modelID: "parakeet.gguf",
                maximumRecordingDurationSeconds: 1,
                latencyProfile: .quality))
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

    func testFileBackedStreamingDoesNotRetainCapturedAudio() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parakeet-file-backed-memory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cliURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        try Data([0x00, 0x01, 0x02]).write(to: modelURL)
        let engine = NemoSpeechEngine(cliPath: cliURL)
        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(
                languageHint: "auto",
                modelID: "parakeet.gguf",
                maximumRecordingDurationSeconds: 80,
                latencyProfile: .quality))

        try engine.startStreamingForFileTranscription()
        let second = [Float](repeating: 0.25, count: 16_000)
        for _ in 0..<70 {
            try second.withUnsafeBufferPointer {
                try engine.pushAudioPCM16kMono($0.baseAddress!, frameCount: $0.count)
            }
        }

        XCTAssertEqual(engine.bufferedAudioSampleCount, 0)
        try await engine.finishStreamingForFileTranscription()
        XCTAssertEqual(engine.bufferedAudioSampleCount, 0)
    }

    func testTranscribeFileRunsNeMoCLIAndParsesStructuredResult() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nemo-engine-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nprintf '%s' '{\"text\":\"NeMo works\",\"language\":\"en\",\"segments\":[{\"text\":\"NeMo works\",\"start\":0,\"end\":1}]}'\n".utf8)
            .write(to: cliURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        let audioURL = root.appendingPathComponent("recording.wav")
        try Data([0x01]).write(to: modelURL)
        try Data([0x02]).write(to: audioURL)

        let engine = NemoSpeechEngine(cliPath: cliURL)
        let config = ASRConfig(
            languageHint: "auto",
            modelID: "parakeet.multilingual",
            latencyProfile: .quality)
        try await engine.prepare(modelAt: modelURL, config: config)

        let transcript = try await engine.transcribeFile(url: audioURL)

        XCTAssertEqual(transcript.text, "NeMo works")
        XCTAssertEqual(transcript.language, "en")
        XCTAssertEqual(transcript.segments, [FinalSegment(text: "NeMo works", startTime: 0, endTime: 1)])
    }

    func testTranscribeFileCancellationStopsRunningNeMoProcess() async throws {
        #if os(macOS)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nemo-engine-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent("started")
        let cliURL = root.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\necho started > '\(marker.path)'\nexec /bin/sleep 30\n".utf8).write(to: cliURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cliURL.path)
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        let audioURL = root.appendingPathComponent("recording.wav")
        try Data([0x00]).write(to: modelURL)
        try Data([0x01]).write(to: audioURL)

        let engine = NemoSpeechEngine(cliPath: cliURL)
        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(languageHint: "auto", modelID: "parakeet.multilingual", latencyProfile: .quality))
        let transcription = Task { try await engine.transcribeFile(url: audioURL) }

        let startupDeadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: marker.path), Date() < startupDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "The fake NeMo process should start before cancellation.")

        let cancellationStartedAt = Date()
        transcription.cancel()
        do {
            _ = try await transcription.value
            XCTFail("A canceled NeMo process must not return success.")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(cancellationStartedAt), 4)
        }
        #endif
    }
}
