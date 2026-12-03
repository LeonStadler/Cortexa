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
            languageHint: "de", modelID: "model.bin",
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

    func testPrepareCancelsAndDrainsActivePartialProcessBeforeReplacingModel() async throws {
        #if os(macOS)
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whisper_partial_cancel_\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let marker = root.appendingPathComponent("started")
        let cli = root.appendingPathComponent("slow-whisper-cli")
        try Data("#!/bin/sh\ntrap '' INT TERM\necho started > '\(marker.path)'\nexec /bin/sleep 30\n".utf8)
            .write(to: cli)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cli.path)

        let firstModel = root.appendingPathComponent("first.bin")
        let replacementModel = root.appendingPathComponent("replacement.bin")
        try Data([0x01]).write(to: firstModel)
        try Data([0x02]).write(to: replacementModel)

        let configuration = ASRConfig(
            languageHint: "en",
            modelID: "test-model",
            latencyProfile: .streaming)
        let engine = WhisperCppEngine(cliPath: cli)
        let latePartial = expectation(description: "cancelled partial must not be published")
        latePartial.isInverted = true
        engine.onPartial = { _ in latePartial.fulfill() }
        try await engine.prepare(modelAt: firstModel, config: configuration)
        try engine.startStreaming()
        let audio = [Float](repeating: 0.1, count: 16_000)
        try audio.withUnsafeBufferPointer {
            try engine.pushAudioPCM16kMono($0.baseAddress!, frameCount: $0.count)
        }

        let startupDeadline = Date().addingTimeInterval(3)
        while !fileManager.fileExists(atPath: marker.path), Date() < startupDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(fileManager.fileExists(atPath: marker.path), "The fake Whisper process should start.")

        let drainStartedAt = Date()
        try await engine.prepare(modelAt: replacementModel, config: configuration)
        XCTAssertLessThan(Date().timeIntervalSince(drainStartedAt), 5)
        XCTAssertNoThrow(try engine.startStreaming())
        engine.resetStreaming()

        await fulfillment(of: [latePartial], timeout: 0.1)
        #endif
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
