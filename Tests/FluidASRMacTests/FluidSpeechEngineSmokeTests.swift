#if os(macOS)
import AVFoundation
import ASRCore
import Darwin
import Foundation
import FluidAudio
import XCTest
@testable import FluidASRMac

private final class LivePartialRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var timestamps: [TimeInterval] = []

    func record() {
        lock.lock()
        timestamps.append(ProcessInfo.processInfo.systemUptime)
        lock.unlock()
    }

    func snapshot() -> [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return timestamps
    }
}

private final class CallbackErrorRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    func record(_ error: Error) {
        lock.lock()
        messages.append(error.localizedDescription)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }
}

final class FluidSpeechEngineSmokeTests: XCTestCase {
    func testFileBackedStreamingCompactsOnlyCommittedSamples() throws {
        var audio = FluidStreamingAudioBuffer(retention: .externalFile)
        let first = (0..<240_000).map(Float.init)
        try first.withUnsafeBufferPointer { try audio.append($0) }
        XCTAssertTrue(audio.shouldDecode)
        let initial = audio.nextWindow()
        XCTAssertEqual(initial.offset, 0)
        XCTAssertEqual(initial.samples, first)
        try audio.advance(to: 192_000)
        XCTAssertEqual(audio.samples.count, 48_000)
        XCTAssertEqual(audio.samples.first, 192_000)
        let next = (240_000..<432_000).map(Float.init)
        try next.withUnsafeBufferPointer { try audio.append($0) }
        let second = audio.nextWindow()
        XCTAssertEqual(second.offset, 192_000)
        XCTAssertEqual(second.samples.count, 240_000)
        XCTAssertEqual(second.samples.first, 192_000)
        XCTAssertEqual(second.samples.last, 431_999)
    }

    func testFileBackedStreamingCatchesUpAndRejectsExcessBacklog() throws {
        var audio = FluidStreamingAudioBuffer(retention: .externalFile)
        let backlog = [Float](repeating: 0, count: 16_000 * 60)
        try backlog.withUnsafeBufferPointer { try audio.append($0) }
        XCTAssertThrowsError(try [Float(0)].withUnsafeBufferPointer { try audio.append($0) }) { error in
            guard case ASREngineError.streamingBacklogExceeded(seconds: 60) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(audio.samples.count, backlog.count)
        _ = audio.nextWindow()
        try audio.advance(to: 192_000)
        XCTAssertTrue(audio.shouldDecode, "A lagging decoder must continue without waiting for new audio.")
        XCTAssertEqual(audio.samples.count, 16_000 * 48)
        XCTAssertEqual(audio.nextWindow().offset, 192_000)
    }

    func testStandaloneStreamingRetainsAudioForItsFinalResult() throws {
        var audio = FluidStreamingAudioBuffer(retention: .fullRecording)
        let samples = [Float](repeating: 0.5, count: 16_000 * 61)
        try samples.withUnsafeBufferPointer { try audio.append($0) }
        _ = audio.nextWindow()
        try audio.advance(to: 192_000)
        XCTAssertEqual(audio.samples.count, samples.count)
        XCTAssertEqual(audio.baseOffset, 0)
        XCTAssertFalse(audio.requiresFileTranscription)
    }

    func testZeroLengthBoundaryTokenDoesNotPreventWindowProgress() {
        let update = makeStreamingWindowUpdate(
            words: [WordTiming(word: "zero", startTime: 0, endTime: 0)], committed: [], baseTime: 0)
        XCTAssertEqual(update.offset, 12 * 16_000)
    }
    func testUnknownModelIDIsRejectedInsteadOfSelectingRedux() async {
        let engine = FluidSpeechEngine()
        let config = ASRConfig(
            languageHint: "en",
            modelID: "unrecognized.phonon-compatible",
            latencyProfile: .quality
        )

        do {
            try await engine.prepare(modelAt: URL(fileURLWithPath: "/missing"), config: config)
            XCTFail("Expected an explicit rejection for an unknown native model ID.")
        } catch {
            guard case let ASREngineError.unsupportedModel(modelID) = error,
                  modelID == config.modelID else {
                XCTFail("Expected an explicit unsupported-model error, got \(error).")
                return
            }
        }
    }

    func testOverlappingWindowsCommitEachWordOnlyOnce() {
        let first = makeStreamingWindowUpdate(words: [
            WordTiming(word: "one", startTime: 0.2, endTime: 0.5),
            WordTiming(word: "two", startTime: 10.8, endTime: 11.3),
            WordTiming(word: "three", startTime: 11.4, endTime: 12.2),
            WordTiming(word: "four", startTime: 13, endTime: 13.5),
        ], committed: [], baseTime: 0)
        let second = makeStreamingWindowUpdate(words: [
            WordTiming(word: "two", startTime: 11.3, endTime: 11.6),
            WordTiming(word: "three", startTime: 11.7, endTime: 12.2),
            WordTiming(word: "two", startTime: 12.3, endTime: 12.6),
            WordTiming(word: "four", startTime: 13, endTime: 13.5),
            WordTiming(word: "five", startTime: 23, endTime: 23.4),
        ], committed: first.committed, baseTime: Double(first.offset) / 16_000)

        XCTAssertEqual(first.committed.map(\.word), ["one", "two"])
        XCTAssertEqual(first.mutable.map(\.word), ["three", "four"])
        XCTAssertEqual(second.committed.map(\.word), ["one", "two", "three", "two", "four"])
        XCTAssertEqual(second.mutable.map(\.word), ["five"])
    }

    func testBothManagedModelsTranscribeThirtyMinuteRecordingOffline() async throws {
        guard let audio = ProcessInfo.processInfo.environment["CORTEXA_NATIVE_LONG_SMOKE_AUDIO"] else {
            throw XCTSkip("Provide a 30-minute 16-kHz mono WAV with speech through the final ten seconds.")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: audio))
        XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        XCTAssertGreaterThanOrEqual(duration, 1_800)
        let availableModelIDs = ["fermion.phonon2", "moondream.parakeet-redux"]
        let modelIDs: [String]
        if let requestedModelID = ProcessInfo.processInfo.environment["CORTEXA_NATIVE_SMOKE_MODEL_ID"] {
            guard availableModelIDs.contains(requestedModelID) else {
                XCTFail("Unsupported CORTEXA_NATIVE_SMOKE_MODEL_ID: \(requestedModelID)")
                return
            }
            modelIDs = [requestedModelID]
        } else {
            modelIDs = availableModelIDs
        }
        for modelID in modelIDs {
            let manifest = try NativeVoiceModelBundle.manifest(modelID: modelID)
            let root = try XCTUnwrap(ProcessInfo.processInfo.environment["CORTEXA_NATIVE_SMOKE_MODEL_ROOT"])
            let url = URL(fileURLWithPath: root).appendingPathComponent(manifest.bundleName)
            try manifest.validate(at: url)
            let engine = FluidSpeechEngine()
            let config = ASRConfig(languageHint: "en", initialPrompt: nil, translationMode: .original,
                modelID: modelID, latencyProfile: .quality)
            try await engine.prepare(modelAt: url, config: config)
            let transcript = try await engine.transcribeFile(url: URL(fileURLWithPath: audio))
            XCTAssertFalse(transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(transcript.segments.isEmpty)
            XCTAssertLessThanOrEqual(transcript.segments.last?.endTime ?? 0, duration + 1)
            XCTAssertGreaterThan(transcript.segments.last?.endTime ?? 0, duration - 10,
                                 "Recognition did not reach speech at the end of the recording.")
        }
    }

    func testReduxTranscribesGermanOffline() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let audio = environment["CORTEXA_NATIVE_GERMAN_SMOKE_AUDIO"],
              let expected = environment["CORTEXA_NATIVE_GERMAN_SMOKE_EXPECTED"] else {
            throw XCTSkip("Provide a German 16-kHz mono WAV and expected phrase to verify Redux language hinting.")
        }
        let modelID = "moondream.parakeet-redux"
        let manifest = try NativeVoiceModelBundle.manifest(modelID: modelID)
        let url: URL
        if let root = environment["CORTEXA_NATIVE_SMOKE_MODEL_ROOT"] {
            url = URL(fileURLWithPath: root).appendingPathComponent(manifest.bundleName)
        } else {
            url = try VoiceModelInstaller.nativeModelURL(modelID: modelID)
        }
        try manifest.validate(at: url)
        let engine = FluidSpeechEngine()
        let config = ASRConfig(languageHint: "de", initialPrompt: nil, translationMode: .original,
            modelID: modelID, latencyProfile: .quality)
        try await engine.prepare(modelAt: url, config: config)

        let transcript = try await engine.transcribeFile(url: URL(fileURLWithPath: audio))
        XCTAssertTrue(transcript.text.localizedCaseInsensitiveContains(expected), transcript.text)
        XCTAssertFalse(transcript.segments.isEmpty)
        XCTAssertEqual(transcript.language, "de")
    }

    func testBothManagedModelsTranscribeAndResetOffline() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let audio = environment["CORTEXA_NATIVE_SMOKE_AUDIO"],
              let expected = environment["CORTEXA_NATIVE_SMOKE_EXPECTED"] else {
            throw XCTSkip("Provide CORTEXA_NATIVE_SMOKE_AUDIO (English 16-kHz mono WAV) and CORTEXA_NATIVE_SMOKE_EXPECTED.")
        }
        let availableModelIDs = ["fermion.phonon2", "moondream.parakeet-redux"]
        let modelIDs: [String]
        if let requestedModelID = environment["CORTEXA_NATIVE_SMOKE_MODEL_ID"] {
            guard availableModelIDs.contains(requestedModelID) else {
                XCTFail("Unsupported CORTEXA_NATIVE_SMOKE_MODEL_ID: \(requestedModelID)")
                return
            }
            modelIDs = [requestedModelID]
        } else {
            modelIDs = availableModelIDs
        }

        for modelID in modelIDs {
            let manifest = try NativeVoiceModelBundle.manifest(modelID: modelID)
            let url: URL
            if let root = environment["CORTEXA_NATIVE_SMOKE_MODEL_ROOT"] {
                url = URL(fileURLWithPath: root).appendingPathComponent(manifest.bundleName)
            } else {
                url = try VoiceModelInstaller.nativeModelURL(modelID: modelID)
            }
            try manifest.validate(at: url)
            let engine = FluidSpeechEngine()
            let config = ASRConfig(languageHint: "en", initialPrompt: nil, translationMode: .original,
                modelID: modelID, latencyProfile: .streaming)
            let preparationStarted = ProcessInfo.processInfo.systemUptime
            try await engine.prepare(modelAt: url, config: config)
            let preparationDuration = ProcessInfo.processInfo.systemUptime - preparationStarted
            let formattedPreparationDuration = String(format: "%.3f", preparationDuration)
            print("\(modelID) model prepare: \(formattedPreparationDuration)s")
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: audio))
            XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
            XCTAssertEqual(file.processingFormat.channelCount, 1)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            let live = expectation(description: "Live text for \(modelID)")
            live.assertForOverFulfill = false
            let partialRecorder = LivePartialRecorder()
            engine.onPartial = { partial in
                guard !partial.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                partialRecorder.record()
                live.fulfill()
            }
            try engine.startStreamingForFileTranscription()
            let firstLiveStarted = ProcessInfo.processInfo.systemUptime
            var audioOffset = 0
            while audioOffset < Int(buffer.frameLength) {
                let chunkCount = min(8_000, Int(buffer.frameLength) - audioOffset)
                try engine.pushAudioPCM16kMono(samples.advanced(by: audioOffset), frameCount: chunkCount)
                audioOffset += chunkCount
                try await Task.sleep(for: .milliseconds(500))
            }
            await fulfillment(of: [live], timeout: 30)
            try await Task.sleep(for: .milliseconds(750))
            try await engine.finishStreamingForFileTranscription()
            let final = try await engine.transcribeFile(
                url: URL(fileURLWithPath: audio),
                configuration: config)
            XCTAssertTrue(final.text.localizedCaseInsensitiveContains(expected), final.text)
            XCTAssertFalse(final.segments.isEmpty)
            let timestamps = partialRecorder.snapshot()
            let intervals = zip(timestamps, timestamps.dropFirst()).map { $1 - $0 }.sorted()
            XCTAssertGreaterThanOrEqual(timestamps.count, 4,
                "Expected repeated live updates for \(modelID).")
            let firstLatency = (timestamps.first ?? .infinity) - firstLiveStarted
            XCTAssertLessThanOrEqual(firstLatency, 2,
                "First live text exceeded two seconds after model preparation for \(modelID).")
            guard !intervals.isEmpty else {
                XCTFail("Expected multiple live updates for \(modelID).")
                engine.resetStreaming()
                continue
            }
            let updateP95 = intervals[Int(ceil(Double(intervals.count) * 0.95)) - 1]
            XCTAssertLessThanOrEqual(updateP95, 2,
                "Live update p95 exceeded two seconds for \(modelID).")
            print("\(modelID) live cadence: partials=\(timestamps.count), first=\(String(format: "%.3f", firstLatency))s, update p95=\(String(format: "%.3f", updateP95))s")
            engine.resetStreaming()
            let transcript = try await engine.transcribeFile(url: URL(fileURLWithPath: audio))
            XCTAssertTrue(transcript.text.localizedCaseInsensitiveContains(expected), transcript.text)
            XCTAssertFalse(transcript.segments.isEmpty)
            for segment in transcript.segments {
                XCTAssertTrue(segment.startTime.isFinite)
                XCTAssertGreaterThanOrEqual(segment.endTime, segment.startTime)
            }
            var warmLatencies: [TimeInterval] = []
            for _ in 0..<21 {
                let firstPartial = expectation(description: "First partial for \(modelID)")
                firstPartial.assertForOverFulfill = false
                engine.onPartial = { partial in
                    if !partial.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        firstPartial.fulfill()
                    }
                }
                try engine.startStreaming()
                let startedAt = Date()
                try engine.pushAudioPCM16kMono(samples, frameCount: min(16_000, Int(buffer.frameLength)))
                await fulfillment(of: [firstPartial], timeout: 2.5)
                let latency = Date().timeIntervalSince(startedAt)
                if warmLatencies.count < 20 { warmLatencies.append(latency) }
                engine.resetStreaming()
            }
            let p95 = warmLatencies.sorted()[Int(ceil(Double(warmLatencies.count) * 0.95)) - 1]
            print("\(modelID) first-partial warm p95: \(String(format: "%.3f", p95))s")
            XCTAssertLessThanOrEqual(p95, 2, "Warm first-partial p95 exceeded two seconds for \(modelID).")
            let stale = expectation(description: "No text after reset for \(modelID)")
            stale.isInverted = true
            engine.onPartial = { _ in stale.fulfill() }
            try engine.startStreaming()
            try engine.pushAudioPCM16kMono(samples, frameCount: Int(buffer.frameLength))
            engine.resetStreaming()
            await fulfillment(of: [stale], timeout: 2)
            try engine.startStreaming()
            engine.resetStreaming()

            let restartedGenerationPartial = expectation(
                description: "New generation partial after callback reset for \(modelID)")
            let transitionRecorder = LivePartialRecorder()
            let transitionErrors = CallbackErrorRecorder()
            var didResetFromCallback = false
            engine.onPartial = { [weak engine] _ in
                transitionRecorder.record()
                guard let engine else { return }
                guard !didResetFromCallback else {
                    restartedGenerationPartial.fulfill()
                    return
                }

                didResetFromCallback = true
                engine.resetStreaming()
                do {
                    try engine.startStreaming()
                    try engine.pushAudioPCM16kMono(
                        samples,
                        frameCount: min(16_000, Int(buffer.frameLength)))
                } catch {
                    transitionErrors.record(error)
                }
            }
            try engine.startStreaming()
            try engine.pushAudioPCM16kMono(
                samples,
                frameCount: min(16_000, Int(buffer.frameLength)))
            await fulfillment(of: [restartedGenerationPartial], timeout: 30)
            engine.resetStreaming()
            XCTAssertTrue(transitionErrors.snapshot().isEmpty, transitionErrors.snapshot().joined(separator: "; "))
            XCTAssertEqual(transitionRecorder.snapshot().count, 2)

            var usage = rusage()
            let result = getrusage(RUSAGE_SELF, &usage)
            XCTAssertEqual(result, 0, "Could not read the ASR smoke process peak resident memory.")
            guard result == 0 else { return }
            print(
                "\(modelID) process peak RSS: \(usage.ru_maxrss) bytes; "
                    + "os=\(ProcessInfo.processInfo.operatingSystemVersionString); "
                    + "physicalMemory=\(ProcessInfo.processInfo.physicalMemory) bytes"
            )
        }
    }
}
#endif
