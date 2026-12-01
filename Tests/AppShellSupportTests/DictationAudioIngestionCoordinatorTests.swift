import ASRCore
import AudioCore
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationAudioIngestionCoordinatorTests: XCTestCase {
    func testCaptureChunkIsJournaledBeforePreprocessedAudioReachesASR() async throws {
        let sessionID = UUID()
        let sessionState = SynchronizedSessionState()
        _ = sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        _ = sessionState.handle(.recordingStarted(sessionID: sessionID))

        let capture = RecordingAudioCapture()
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: DispatchQueue(label: "dictation-audio-ingestion-test"),
            maximumBufferedFrames: 2_000)
        let journal = RecordingAudioJournalStore()
        let engine = RecordingSpeechRecognitionEngine()
        let audioProcessed = expectation(description: "capture samples are pushed to ASR")
        engine.onAudioPushed = {
            XCTAssertFalse(journal.appendedChunks.isEmpty, "Audio must be journaled before ASR ingestion.")
            audioProcessed.fulfill()
        }

        let coordinator = DictationAudioIngestionCoordinator(
            captureCoordinator: captureCoordinator,
            audioJournalStore: journal,
            audioProcessingCoordinator: DictationAudioProcessingCoordinator(),
            sessionState: sessionState,
            audioConfigurationProvider: { AudioProcessingConfiguration() },
            engineProvider: { engine },
            sessionEventHandler: { event, activeSessionID in
                sessionState.handle(event, forSessionID: activeSessionID)
            },
            abortHandler: { _, _ in XCTFail("Unexpected audio ingestion abort") })

        try coordinator.start(sessionID: sessionID)
        let samples = [Float](repeating: 0.25, count: 800)
        capture.emit(
            AudioChunk(
                pcm16kMonoFloat: samples,
                sampleRate: 16_000,
                channelCount: 1,
                frameCount: samples.count))
        try await coordinator.stopAndDrain()
        await fulfillment(of: [audioProcessed], timeout: 2)

        XCTAssertEqual(journal.appendedChunks, [samples])
        XCTAssertEqual(engine.pushedSampleCount, samples.count)
        XCTAssertEqual(sessionState.snapshot().state, .transcribingStreaming)
    }
}

private final class RecordingAudioCapture: AudioCapture {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: ((AudioInterruptionEvent) -> Void)?

    func requestPermissions() async -> Bool { true }
    func start() throws {}
    func stop() throws {}

    func emit(_ chunk: AudioChunk) {
        onChunk?(chunk)
    }
}

private final class RecordingAudioJournalStore: DictationAudioJournalControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var storedChunks: [[Float]] = []

    var hasActiveJobOrJournal: Bool { true }
    var isAudioJournalOpen: Bool { true }
    var appendedChunks: [[Float]] {
        lock.lock()
        defer { lock.unlock() }
        return storedChunks
    }

    func appendAudio(sessionID: UUID, samples: [Float]) throws {
        lock.lock()
        defer { lock.unlock() }
        storedChunks.append(samples)
    }

    func flushAudioJournalBuffer() throws {}
    func clearAudioJournalBuffer() {}
    func finishAudioJournal() async throws {}
    func finishAndClearSession(sessionID: UUID, onError: @escaping (Error) -> Void) {}
    func waitForJournalFinish() async {}
}

private final class RecordingSpeechRecognitionEngine: SpeechRecognitionEngine, @unchecked Sendable {
    var onFailure: ((Error) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onPartial: ((PartialTranscript) -> Void)?
    var onFinalSegment: ((FinalSegment) -> Void)?
    var onAudioPushed: (() -> Void)?

    private let lock = NSLock()
    private var storedPushedSampleCount = 0

    var pushedSampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedPushedSampleCount
    }

    func prepare(modelAt path: URL, config: ASRConfig) async throws {}
    func startStreaming() throws {}
    func startStreamingForFileTranscription() throws {}

    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {
        lock.lock()
        storedPushedSampleCount += frameCount
        lock.unlock()
        onAudioPushed?()
    }

    func finishStreamingForFileTranscription() async throws {}
    func stopStreaming() async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func resetStreaming() {}
    func cancelStreaming() {}
    func releaseResources() {}
    func transcribeFile(url: URL) async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }
}
