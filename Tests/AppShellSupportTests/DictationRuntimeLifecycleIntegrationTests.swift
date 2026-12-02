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
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { _ in })
        let statuses = LockedRuntimeStatuses()
        runtime.onStatus = { statuses.append($0) }

        await runtime.start(options: Self.startOptions())
        XCTAssertEqual(capture.waitUntilStartBegins(), .success)

        await runtime.cancel()
        await runtime.saveDictationAndPrepareForTermination()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(statuses.values.contains(.recording))
        XCTAssertTrue(capture.didStop)
        XCTAssertTrue(engine.didCancelStreaming)
    }

    func testLiveASRFailureCallbackFailsAndCleansUpTheRuntimeSession() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-asr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { _ in })
        let recordingExpectation = expectation(description: "Runtime reaches recording")
        let failureExpectation = expectation(description: "ASR failure reaches runtime")
        runtime.onStatus = { status in
            if status == .recording {
                recordingExpectation.fulfill()
            } else if status == .error {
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
        let failedJob = try XCTUnwrap(runtime.jobMaintenanceStore.loadRecoverableDictations().first)
        XCTAssertEqual(failedJob.state, .failed)
        XCTAssertTrue(failedJob.failureMessage?.contains("Live transcription failed") == true)
    }

    func testFinalizePipelinePersistsResultAndUsesInjectedClipboardDelivery() async throws {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cortexa-runtime-finalize-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let capture = ImmediateAudioCapture()
        let engine = RuntimeLifecycleTestEngine()
        engine.resultText = "final transcript from runtime"
        let clipboard = LockedRuntimeClipboard()
        let runtime = makeRuntime(
            storageRoot: storageRoot,
            capture: capture,
            engine: engine,
            copyTranscriptToClipboard: { clipboard.copy($0) })
        let recordingExpectation = expectation(description: "Runtime reaches recording")
        let finalTranscriptExpectation = expectation(description: "Runtime finalizes and persists text")
        let finalEvent = LockedRuntimeFinalTranscript()
        runtime.onStatus = { status in
            if status == .recording {
                recordingExpectation.fulfill()
            }
        }
        runtime.onFinalTranscript = { event in
            finalEvent.store(event)
            finalTranscriptExpectation.fulfill()
        }

        let options = DictationStartOptions(
            mode: .finalize,
            language: .english,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "fermion.phonon2",
            selectedVoiceModelID: "fermion.phonon2",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .clipboardOnly,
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

        await runtime.start(options: options)
        await fulfillment(of: [recordingExpectation], timeout: 5)
        capture.emit(AudioChunk(
            pcm16kMonoFloat: Array(repeating: 0.25, count: 16_000),
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: 16_000))
        await runtime.stop()
        await fulfillment(of: [finalTranscriptExpectation], timeout: 5)

        XCTAssertEqual(clipboard.value, "final transcript from runtime")
        XCTAssertEqual(finalEvent.value?.text, "final transcript from runtime")
        XCTAssertEqual(finalEvent.value?.deliveryOutcome, .copiedToClipboard)
        XCTAssertNotNil(finalEvent.value?.jobID)
        XCTAssertTrue(capture.didStop)
        let persistedEntries = try runtime.jobMaintenanceStore.loadCompletedHistoryEntries()
        XCTAssertEqual(persistedEntries.count, 1)
        XCTAssertEqual(persistedEntries.first?.id, finalEvent.value?.jobID)
        XCTAssertEqual(persistedEntries.first?.text, "final transcript from runtime")
    }

    private func makeRuntime(
        storageRoot: URL,
        capture: any AudioCapture,
        engine: RuntimeLifecycleTestEngine,
        copyTranscriptToClipboard: @escaping @Sendable (String) -> Void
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
                nativeModelURLProvider: { _ in modelURL }),
            requestAccessibilityPermission: { _ in true },
            copyTranscriptToClipboard: copyTranscriptToClipboard)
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

    func emit(_ chunk: AudioChunk) {
        onChunk?(chunk)
    }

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
    var resultText = ""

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
        FinalTranscript(text: resultText, segments: [], language: nil)
    }
    func resetStreaming() {}
    func cancelStreaming() {
        lock.lock()
        storedDidCancelStreaming = true
        lock.unlock()
    }
    func releaseResources() {}
    func transcribeFile(url: URL) async throws -> FinalTranscript {
        FinalTranscript(text: resultText, segments: [], language: nil)
    }
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }

    func emitFailure() {
        onFailure?(NSError(domain: "RuntimeLifecycleTestEngine", code: 1))
    }
}

private final class LockedRuntimeClipboard: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = ""

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func copy(_ text: String) {
        lock.lock()
        storedValue = text
        lock.unlock()
    }
}

private final class LockedRuntimeFinalTranscript: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: FinalTranscriptEvent?

    var value: FinalTranscriptEvent? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func store(_ event: FinalTranscriptEvent) {
        lock.lock()
        storedValue = event
        lock.unlock()
    }
}

private final class LockedRuntimeStatuses: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [DictationRuntimeStatus] = []

    var values: [DictationRuntimeStatus] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    func append(_ value: DictationRuntimeStatus) {
        lock.lock()
        storedValues.append(value)
        lock.unlock()
    }
}
