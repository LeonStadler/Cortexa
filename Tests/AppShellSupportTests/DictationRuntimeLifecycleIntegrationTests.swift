import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationRuntimeLifecycleIntegrationTests: XCTestCase {
    func testCancelDuringCaptureActivationNeverPublishesRecordingState() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-lifecycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = BlockingStartAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let runtime = makeRuntime(storageRoot: storageRoot, capture: capture, engine: engine)
        let statuses = LockedRuntimeStatuses()
        runtime.onStatus = { statuses.append($0) }

        await runtime.start(options: Self.startOptions())
        XCTAssertEqual(capture.waitUntilStartBegins(), .success)

        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(statuses.values.contains("Recording"))
        XCTAssertTrue(capture.didStop)
        XCTAssertTrue(engine.didCancelStreaming)
    }

    func testLiveASRFailureCallbackFailsAndCleansUpTheRuntimeSession() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-asr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let runtime = makeRuntime(storageRoot: storageRoot, capture: capture, engine: engine)
        let recordingExpectation = expectation(description: "Runtime reaches recording")
        let failureExpectation = expectation(description: "ASR failure reaches runtime")
        runtime.onStatus = { status in
            if status == "Recording" {
                recordingExpectation.fulfill()
            } else if status == "Error" {
                failureExpectation.fulfill()
            }
        }

        await runtime.start(options: Self.startOptions())
        await fulfillment(of: [recordingExpectation], timeout: 5)
        engine.emitFailure()
        await fulfillment(of: [failureExpectation], timeout: 5)
        await runtime.saveDictationAndPrepareForTermination()

        XCTAssertTrue(capture.didStop)
        XCTAssertTrue(engine.didCancelStreaming)
    }

    private func makeRuntime(
        storageRoot: URL,
        capture: any AudioCapture,
        engine: RuntimeLifecycleTestEngine
    ) -> DictationRuntime {
        let initialEngine = RuntimeLifecycleTestEngine()
        let modelURL = storageRoot.appendingPathComponent("phonon2.mlmodelc")
        let adapters = DictationRuntimeAdapters(
            audioCapture: capture,
            initialSpeechEngine: initialEngine,
            initialSpeechRuntime: .whisperCpp,
            makeSpeechEngine: { runtime in
                runtime == .fluidAudio ? engine : RuntimeLifecycleTestEngine()
            },
            speechModelArtifactLocator: SpeechModelArtifactLocator(
                whisperModelsDirectoryProvider: { storageRoot },
                parakeetModelURLProvider: { _ in modelURL },
                nativeModelURLProvider: { _ in modelURL }))
        return DictationRuntime(
            storageRootDirectory: storageRoot,
            reprocessingOperation: nil,
            microphonePermissionOperation: { true },
            adapters: adapters)
    }

    private static func startOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "fermion.phonon2",
            selectedVoiceModelID: "fermion.phonon2",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }
}

private final class BlockingStartAudioCapture: AudioCapture, @unchecked Sendable {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: ((AudioInterruptionEvent) -> Void)?

    private let startBegan = DispatchSemaphore(value: 0)
    private let resumeStart = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stopped = false

    var didStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func requestPermissions() async -> Bool { true }

    func start() throws {
        startBegan.signal()
        resumeStart.wait()
    }

    func stop() throws {
        lock.lock()
        stopped = true
        lock.unlock()
        resumeStart.signal()
    }

    func waitUntilStartBegins() -> DispatchTimeoutResult {
        startBegan.wait(timeout: .now() + 5)
    }
}

private final class ImmediateAudioCapture: AudioCapture, @unchecked Sendable {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: ((AudioInterruptionEvent) -> Void)?

    private let lock = NSLock()
    private var storedDidStop = false

    var didStop: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedDidStop
    }

    func requestPermissions() async -> Bool { true }
    func start() throws {}
    func stop() throws {
        lock.lock()
        storedDidStop = true
        lock.unlock()
    }
}

private final class RuntimeLifecycleTestEngine: SpeechRecognitionEngine, @unchecked Sendable {
    var onFailure: ((Error) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onPartial: ((PartialTranscript) -> Void)?
    var onFinalSegment: ((FinalSegment) -> Void)?

    private let lock = NSLock()
    private var storedDidCancelStreaming = false

    var didCancelStreaming: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedDidCancelStreaming
    }

    func prepare(modelAt path: URL, config: ASRConfig) async throws {}
    func startStreaming() throws {}
    func startStreamingForFileTranscription() throws {}
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {}
    func finishStreamingForFileTranscription() async throws {}
    func stopStreaming() async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func resetStreaming() {}
    func cancelStreaming() {
        lock.lock()
        storedDidCancelStreaming = true
        lock.unlock()
    }
    func releaseResources() {}
    func transcribeFile(url: URL) async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }

    func emitFailure() {
        onFailure?(NSError(domain: "RuntimeLifecycleTestEngine", code: 1))
    }
}

private final class LockedRuntimeStatuses: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [String] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    func append(_ value: String) {
        lock.lock()
        storedValues.append(value)
        lock.unlock()
    }
}
