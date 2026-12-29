import ASRCore
import AudioCore
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationAudioIngestionCoordinatorTests: XCTestCase {
    func testSessionBindingSurvivesProviderChangeAndRejectsStaleCleanup() async throws {
        let sessionID = UUID()
        let first = RecordingSpeechRecognitionEngine()
        let second = RecordingSpeechRecognitionEngine()
        let provider = TestEngineSelection(first)
        let coordinator = DictationAudioIngestionCoordinator(
            captureCoordinator: AudioCaptureSessionCoordinator(
                capture: RecordingAudioCapture(),
                processingQueue: AudioProcessingQueue(label: "asr-binding-test", qos: .userInitiated),
                maximumBufferedFrames: 2_000),
            audioJournalStore: RecordingAudioJournalStore(appendError: nil),
            audioProcessingCoordinator: DictationAudioProcessingCoordinator(),
            sessionState: makeRunningSession(sessionID: sessionID),
            audioConfigurationProvider: { AudioProcessingConfiguration() },
            engineProvider: { provider.current },
            abortHandler: { _, _ in XCTFail("Unexpected abort") })
        try coordinator.prepareStreaming(sessionID: sessionID)
        provider.current = second
        let bound = try coordinator.engine(for: sessionID)
        XCTAssertTrue(bound === first)
        XCTAssertThrowsError(try coordinator.engine(for: UUID()))
        await coordinator.cancelStreaming(sessionID: UUID())
        XCTAssertTrue(try coordinator.engine(for: sessionID) === first)
        await coordinator.cancelStreaming(sessionID: sessionID)
        XCTAssertThrowsError(try coordinator.engine(for: sessionID))
        let nextID = UUID()
        try coordinator.prepareStreaming(sessionID: nextID)
        XCTAssertTrue(try coordinator.engine(for: nextID) === second)
        await coordinator.cancelStreaming(sessionID: sessionID)
        XCTAssertTrue(try coordinator.engine(for: nextID) === second)
        await coordinator.cancelStreaming(sessionID: nextID)
    }

    func testCaptureChunkIsJournaledBeforePreprocessedAudioReachesASR() async throws {
        let sessionID = UUID()
        let sessionState = DictationSessionOwner()
        _ = sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        _ = sessionState.handle(.recordingStarted(sessionID: sessionID))

        let capture = RecordingAudioCapture()
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(
                label: "dictation-audio-ingestion-test",
                qos: .userInitiated),
            maximumBufferedFrames: 2_000)
        let journal = RecordingAudioJournalStore(appendError: nil)
        let engine = RecordingSpeechRecognitionEngine()
        let audioProcessed = expectation(description: "capture samples are pushed to ASR")
        engine.onAudioPushed = {
            XCTAssertFalse(journal.appendedChunks.isEmpty, "Audio must be journaled before ASR ingestion.")
            XCTAssertEqual(sessionState.handle(.partialSegment(sessionID: sessionID, text: "immediate partial")),
                           .applied, "A synchronous ASR partial must not overtake the streaming transition.")
            audioProcessed.fulfill()
        }

        let coordinator = DictationAudioIngestionCoordinator(
            captureCoordinator: captureCoordinator,
            audioJournalStore: journal,
            audioProcessingCoordinator: DictationAudioProcessingCoordinator(),
            sessionState: sessionState,
            audioConfigurationProvider: { AudioProcessingConfiguration() },
            engineProvider: { engine },
            abortHandler: { _, _ in XCTFail("Unexpected audio ingestion abort") })

        try coordinator.prepareStreaming(sessionID: sessionID)
        try coordinator.start(sessionID: sessionID, permit: AudioCaptureStartPermit(sessionID: sessionID))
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
        XCTAssertEqual(sessionState.snapshot().uncommittedTail, "immediate partial")
    }

    func testJournalFailureStopsIngestionAndRequestsSessionAbort() async throws {
        let sessionID = UUID()
        let sessionState = makeRunningSession(sessionID: sessionID)
        let capture = RecordingAudioCapture()
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(
                label: "dictation-audio-journal-failure-test",
                qos: .userInitiated),
            maximumBufferedFrames: 2_000)
        let journal = RecordingAudioJournalStore(appendError: AudioJournalTestError.writeFailed)
        let engine = RecordingSpeechRecognitionEngine()
        let abortRequested = expectation(description: "journal failure aborts the active session")
        engine.onAudioPushed = {
            XCTFail("ASR ingestion must stop when the durable audio journal fails.")
        }

        let coordinator = makeCoordinator(
            captureCoordinator: captureCoordinator,
            journal: journal,
            engine: engine,
            sessionState: sessionState,
            abortHandler: { reason, activeSessionID in
                XCTAssertEqual(activeSessionID, sessionID)
                XCTAssertTrue(reason.contains("journal"))
                abortRequested.fulfill()
            })

        try coordinator.prepareStreaming(sessionID: sessionID)
        try coordinator.start(sessionID: sessionID, permit: AudioCaptureStartPermit(sessionID: sessionID))
        capture.emit(makeChunk())
        try await coordinator.stopAndDrain()
        await fulfillment(of: [abortRequested], timeout: 2)

        XCTAssertTrue(journal.appendedChunks.isEmpty)
        XCTAssertEqual(engine.pushedSampleCount, 0)
    }

    func testCaptureInterruptionUpdatesSessionBeforeRequestingAbort() async throws {
        let sessionID = UUID()
        let sessionState = makeRunningSession(sessionID: sessionID)
        let capture = RecordingAudioCapture()
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(
                label: "dictation-audio-interruption-test",
                qos: .userInitiated),
            maximumBufferedFrames: 2_000)
        let abortRequested = expectation(description: "interruption transition precedes abort")
        let coordinator = makeCoordinator(
            captureCoordinator: captureCoordinator,
            journal: RecordingAudioJournalStore(appendError: nil),
            engine: RecordingSpeechRecognitionEngine(),
            sessionState: sessionState,
            abortHandler: { _, activeSessionID in
                XCTAssertEqual(activeSessionID, sessionID)
                XCTAssertEqual(
                    sessionState.snapshot().state,
                    .error(recoverable: true, message: "Audio interruption: route changed"))
                abortRequested.fulfill()
            })

        try coordinator.prepareStreaming(sessionID: sessionID)
        try coordinator.start(sessionID: sessionID, permit: AudioCaptureStartPermit(sessionID: sessionID))
        capture.interrupt(.routeChanged(description: "route changed"))
        await fulfillment(of: [abortRequested], timeout: 2)
    }

    func testCaptureChunkFromPreviousSessionIsIgnored() async throws {
        let activeSessionID = UUID()
        let sessionState = makeRunningSession(sessionID: activeSessionID)
        let capture = RecordingAudioCapture()
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(
                label: "dictation-stale-audio-session-test",
                qos: .userInitiated),
            maximumBufferedFrames: 2_000)
        let journal = RecordingAudioJournalStore(appendError: nil)
        let engine = RecordingSpeechRecognitionEngine()
        let coordinator = makeCoordinator(
            captureCoordinator: captureCoordinator,
            journal: journal,
            engine: engine,
            sessionState: sessionState,
            abortHandler: { _, _ in XCTFail("A stale chunk must not abort the current session.") })

        try coordinator.prepareStreaming(sessionID: activeSessionID)
        let staleSessionID = UUID()
        try coordinator.start(sessionID: staleSessionID, permit: AudioCaptureStartPermit(sessionID: staleSessionID))
        capture.emit(makeChunk())
        try await coordinator.stopAndDrain()

        XCTAssertTrue(journal.appendedChunks.isEmpty)
        XCTAssertEqual(engine.pushedSampleCount, 0)
        XCTAssertEqual(sessionState.snapshot().sessionID, activeSessionID)
    }

    func testChunkQueuedBeforeStopIsNotPushedAfterSessionEntersFinalizing() async throws {
        let sessionID = UUID()
        let sessionState = makeRunningSession(sessionID: sessionID)
        let capture = RecordingAudioCapture()
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(
                label: "dictation-stop-audio-race-test",
                qos: .userInitiated),
            maximumBufferedFrames: 2_000)
        let journal = RecordingAudioJournalStore(appendError: nil)
        let engine = RecordingSpeechRecognitionEngine()
        let chunkProcessed = expectation(description: "queued chunk reaches the session guard")
        let coordinator = DictationAudioIngestionCoordinator(
            captureCoordinator: captureCoordinator,
            audioJournalStore: journal,
            audioProcessingCoordinator: DictationAudioProcessingCoordinator(),
            sessionState: sessionState,
            audioConfigurationProvider: {
                _ = sessionState.handle(.stopRequested(sessionID: sessionID), forSessionID: sessionID)
                chunkProcessed.fulfill()
                return AudioProcessingConfiguration()
            },
            engineProvider: { engine },
            abortHandler: { _, _ in XCTFail("A stop race must not abort the session.") })

        try coordinator.prepareStreaming(sessionID: sessionID)
        try coordinator.start(sessionID: sessionID, permit: AudioCaptureStartPermit(sessionID: sessionID))
        capture.emit(makeChunk())
        try await coordinator.stopAndDrain()
        await fulfillment(of: [chunkProcessed], timeout: 2)

        XCTAssertEqual(sessionState.snapshot().state, .finalizing)
        XCTAssertEqual(engine.pushedSampleCount, 0)
        XCTAssertEqual(journal.appendedChunks.count, 1, "Captured audio stays journaled across stop.")
    }

    private func makeRunningSession(sessionID: UUID) -> DictationSessionOwner {
        let sessionState = DictationSessionOwner()
        _ = sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        _ = sessionState.handle(.recordingStarted(sessionID: sessionID))
        return sessionState
    }

    private func makeCoordinator(
        captureCoordinator: AudioCaptureSessionCoordinator,
        journal: RecordingAudioJournalStore,
        engine: RecordingSpeechRecognitionEngine,
        sessionState: DictationSessionOwner,
        abortHandler: @escaping DictationAudioIngestionCoordinator.AbortHandler
    ) -> DictationAudioIngestionCoordinator {
        DictationAudioIngestionCoordinator(
            captureCoordinator: captureCoordinator,
            audioJournalStore: journal,
            audioProcessingCoordinator: DictationAudioProcessingCoordinator(),
            sessionState: sessionState,
            audioConfigurationProvider: { AudioProcessingConfiguration() },
            engineProvider: { engine },
            abortHandler: abortHandler)
    }

    private func makeChunk() -> AudioChunk {
        let samples = [Float](repeating: 0.25, count: 800)
        return AudioChunk(
            pcm16kMonoFloat: samples,
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: samples.count)
    }
}

private final class RecordingAudioCapture: AudioCapture {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    func requestPermissions() async -> Bool { true }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try permit.begin(sessionID: sessionID)
        try start()
        if permit.isCancelled {
            try stop()
            throw CancellationError()
        }
    }
    func start() throws {}
    func stop() throws {}

    func emit(_ chunk: AudioChunk) {
        onChunk?(chunk)
    }

    func interrupt(_ event: AudioInterruptionEvent) {
        onInterruption?(event)
    }
}

private final class RecordingAudioJournalStore: DictationAudioJournalControlling, @unchecked Sendable {
    private let lock = NSLock()
    private let appendError: Error?
    private var storedChunks: [[Float]] = []

    init(appendError: Error?) {
        self.appendError = appendError
    }

    var hasActiveJobOrJournal: Bool { true }
    var isAudioJournalOpen: Bool { true }
    var appendedChunks: [[Float]] {
        lock.lock()
        defer { lock.unlock() }
        return storedChunks
    }

    func appendAudio(sessionID: UUID, samples: [Float]) throws {
        if let appendError {
            throw appendError
        }
        lock.lock()
        defer { lock.unlock() }
        storedChunks.append(samples)
    }

    func appendAudio(sessionID: UUID, samples: [Float], sampleBudget: PCMJournalSampleBudget) throws {
        try appendAudio(sessionID: sessionID, samples: samples)
        sampleBudget.confirm(samples.count)
    }

    func flushAudioJournalBuffer() throws {}
    func clearAudioJournalBuffer() {}
    func finishAudioJournal() async throws {}
    func finishAndClearSession(sessionID: UUID, onError: @escaping (Error) -> Void) {}
    func waitForJournalFinish() async {}
}

private enum AudioJournalTestError: Error {
    case writeFailed
}

private final class TestEngineSelection: @unchecked Sendable {
    var current: RecordingSpeechRecognitionEngine

    init(_ current: RecordingSpeechRecognitionEngine) {
        self.current = current
    }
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
    func cancelStreamingAndWait() async { cancelStreaming() }
    func releaseResources() {}
    func transcribeFile(url: URL) async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }
}
