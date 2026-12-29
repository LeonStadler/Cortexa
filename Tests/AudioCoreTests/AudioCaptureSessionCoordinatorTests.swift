import ASRCore
import Foundation
import XCTest
@testable import AudioCore

final class AudioCaptureSessionCoordinatorTests: XCTestCase {
    func testSessionStartUsesTheDictationIdentityForCapturePermit() throws {
        let capture = RecordingAudioCapture()
        let sessionID = UUID()
        let permit = AudioCaptureStartPermit(sessionID: sessionID)
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.session-identity", qos: .userInitiated),
            maximumBufferedFrames: 8)
        try coordinator.start(
            sampleBudget: PCMJournalSampleBudget(maximumSamples: 8), permit: permit, sessionID: sessionID,
            handleChunk: { _ in }, onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in })
        XCTAssertEqual(capture.lastPermitSessionID, sessionID)
        XCTAssertTrue(capture.lastPermit === permit)
        try coordinator.stop()
    }

    func testCancelledCompetingPermitDoesNotReplaceActiveCaptureCallbacks() throws {
        let capture = RecordingAudioCapture()
        let first = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.session-first", qos: .userInitiated),
            maximumBufferedFrames: 8)
        let second = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.session-second", qos: .userInitiated),
            maximumBufferedFrames: 8)
        let recorder = AudioSampleRecorder()
        let firstID = UUID()
        let firstPermit = AudioCaptureStartPermit(sessionID: firstID)
        try first.start(sampleBudget: PCMJournalSampleBudget(maximumSamples: 8), permit: firstPermit,
                        sessionID: firstID, handleChunk: { recorder.append($0.pcm16kMonoFloat[0]) },
                        onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in })
        let secondID = UUID()
        let secondPermit = AudioCaptureStartPermit(sessionID: secondID)
        secondPermit.cancel()
        XCTAssertThrowsError(try second.start(
            sampleBudget: PCMJournalSampleBudget(maximumSamples: 8), permit: secondPermit, sessionID: secondID,
            handleChunk: { _ in XCTFail("A rejected session must not receive audio.") },
            onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in }))
        capture.emit(chunk(sample: 0.25))
        capture.chunkToEmitOnStop = chunk(sample: 0.75)
        try first.stop()
        XCTAssertEqual(recorder.samples, [0.25, 0.75])
        XCTAssertTrue(capture.lastPermit === firstPermit)
    }

    func testReleasingCoordinatorDoesNotStopFromCallbackOrReleaseActiveCapture() throws {
        let capture = RecordingAudioCapture()
        var first: AudioCaptureSessionCoordinator? = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.release.first", qos: .userInitiated),
            maximumBufferedFrames: 8)
        try first?.start(handleChunk: { _ in }, onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in })
        first = nil
        XCTAssertFalse(capture.didStop)
        let second = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.release.second", qos: .userInitiated),
            maximumBufferedFrames: 8)
        XCTAssertThrowsError(try second.start(
            handleChunk: { _ in }, onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in }))
        try second.stop()
    }

    func testTerminalStopErrorPreservesUnderlyingDescription() {
        let underlying = NSError(domain: "capture.test", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Converter tail unavailable"
        ])
        XCTAssertEqual(AudioCaptureTerminalStopError(underlying: underlying).localizedDescription,
                       underlying.localizedDescription)
    }

    func testStopBeforeStartAndAfterFailedStartDoesNotStopCapture() throws {
        let capture = FailingStartCapture()
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.failed-start", qos: .userInitiated),
            maximumBufferedFrames: 8)
        try coordinator.stop()
        XCTAssertThrowsError(try coordinator.start(
            handleChunk: { _ in }, onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in }))
        try coordinator.stop()
        XCTAssertEqual(capture.stopCount.value, 0)
    }

    func testTerminalStopFailureReleasesCaptureForNextSession() throws {
        let capture = TerminalStopCapture()
        let first = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.terminal.first", qos: .userInitiated),
            maximumBufferedFrames: 8)
        try first.start(handleChunk: { _ in }, onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in })
        XCTAssertThrowsError(try first.stop()) { XCTAssertTrue($0 is AudioCaptureTerminalStopError) }
        try first.stop()
        XCTAssertEqual(capture.stopCount.value, 1)
        let second = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.terminal.second", qos: .userInitiated),
            maximumBufferedFrames: 8)
        try second.start(handleChunk: { _ in }, onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in })
        XCTAssertThrowsError(try second.stop()) { XCTAssertTrue($0 is AudioCaptureTerminalStopError) }
        try second.stop()
    }

    func testCompetingCoordinatorCannotReplaceActiveCallbacks() throws {
        let capture = RecordingAudioCapture()
        let recorder = AudioSampleRecorder()
        let first = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.owner.first", qos: .userInitiated),
            maximumBufferedFrames: 8)
        let second = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(label: "capture.owner.second", qos: .userInitiated),
            maximumBufferedFrames: 8)
        try first.start(handleChunk: { recorder.append($0.pcm16kMonoFloat[0]) },
                        onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in })
        XCTAssertThrowsError(try second.start(
            handleChunk: { _ in XCTFail("The competing session must not receive audio.") },
            onOverflow: {}, onInvalidChunk: {}, onInterruption: { _ in }))
        try second.stop()
        capture.emit(chunk(sample: 0.25))
        try first.stop()
        XCTAssertEqual(recorder.samples, [0.25])
    }

    func testDispatchQueueCompatibilityInitializerPreservesCaptureDrain() throws {
        let capture = RecordingAudioCapture()
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: DispatchQueue(label: "AudioCaptureSessionCoordinatorTests.legacy-queue"),
            maximumBufferedFrames: 8)
        let recorder = AudioSampleRecorder()

        try coordinator.start(
            handleChunk: { recorder.append($0.pcm16kMonoFloat[0]) },
            onOverflow: { XCTFail("The compatibility queue should accept this chunk.") },
            onInvalidChunk: { XCTFail("The test chunk is valid.") },
            onInterruption: { _ in XCTFail("No interruption was requested.") })
        capture.emit(chunk(sample: 0.5))

        try coordinator.stop()

        XCTAssertEqual(recorder.samples, [0.5])
    }

    func testStopDrainsCaptureTailAfterCaptureReturns() throws {
        let queue = AudioProcessingQueue(
            label: "AudioCaptureSessionCoordinatorTests.drain",
            qos: .userInitiated)
        let capture = RecordingAudioCapture()
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: queue,
            maximumBufferedFrames: 8)
        let recorder = AudioSampleRecorder()

        try coordinator.start(
            handleChunk: { recorder.append($0.pcm16kMonoFloat[0]) },
            onOverflow: { XCTFail("The test chunks fit the processing queue.") },
            onInvalidChunk: { XCTFail("The test chunks are valid.") },
            onInterruption: { _ in XCTFail("No interruption was requested.") })
        capture.emit(chunk(sample: 0.25))
        capture.chunkToEmitOnStop = chunk(sample: 0.75)

        try coordinator.stop()

        XCTAssertTrue(capture.didStart)
        XCTAssertTrue(capture.didStop)
        XCTAssertEqual(recorder.samples, [0.25, 0.75])
    }

    func testAsyncStopAndDrainWaitsForCaptureTail() async throws {
        let queue = AudioProcessingQueue(
            label: "AudioCaptureSessionCoordinatorTests.async-drain",
            qos: .userInitiated)
        let capture = RecordingAudioCapture()
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: queue,
            maximumBufferedFrames: 8)
        let recorder = AudioSampleRecorder()

        try coordinator.start(
            handleChunk: { recorder.append($0.pcm16kMonoFloat[0]) },
            onOverflow: { XCTFail("The test chunks fit the processing queue.") },
            onInvalidChunk: { XCTFail("The test chunks are valid.") },
            onInterruption: { _ in XCTFail("No interruption was requested.") })
        capture.emit(chunk(sample: 0.25))
        capture.chunkToEmitOnStop = chunk(sample: 0.75)

        try await coordinator.stopAndDrain()

        XCTAssertTrue(capture.didStart)
        XCTAssertTrue(capture.didStop)
        XCTAssertEqual(recorder.samples, [0.25, 0.75])
    }

    func testInvalidCaptureChunkUsesDedicatedFailureHandler() throws {
        let capture = RecordingAudioCapture()
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: AudioProcessingQueue(
                label: "AudioCaptureSessionCoordinatorTests.invalid",
                qos: .userInitiated),
            maximumBufferedFrames: 8)
        let invalidChunkCount = LockedEventCounter()
        let processedChunkCount = LockedEventCounter()

        try coordinator.start(
            handleChunk: { _ in processedChunkCount.increment() },
            onOverflow: { XCTFail("An invalid chunk is not an overflow.") },
            onInvalidChunk: { invalidChunkCount.increment() },
            onInterruption: { _ in XCTFail("No interruption was requested.") })
        capture.emit(AudioChunk(
            pcm16kMonoFloat: [0.5], sampleRate: 16_000, channelCount: 1, frameCount: 2))
        try coordinator.stop()

        XCTAssertEqual(invalidChunkCount.value, 1)
        XCTAssertEqual(processedChunkCount.value, 0)
    }

    func testBackpressureOverflowUsesDedicatedFailureHandler() throws {
        let queue = AudioProcessingQueue(
            label: "AudioCaptureSessionCoordinatorTests.overflow",
            qos: .userInitiated)
        let capture = RecordingAudioCapture()
        let coordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: queue,
            maximumBufferedFrames: 1)
        let queueBlocked = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        let overflowCount = LockedEventCounter()
        let processedChunkCount = LockedEventCounter()

        try coordinator.start(
            handleChunk: { _ in processedChunkCount.increment() },
            onOverflow: { overflowCount.increment() },
            onInvalidChunk: { XCTFail("Both test chunks are valid.") },
            onInterruption: { _ in XCTFail("No interruption was requested.") })
        queue.enqueue {
            queueBlocked.signal()
            releaseQueue.wait()
        }
        XCTAssertEqual(queueBlocked.wait(timeout: .now() + 2), .success)

        capture.emit(chunk(sample: 0.25))
        capture.emit(chunk(sample: 0.75))
        XCTAssertEqual(overflowCount.value, 1)

        releaseQueue.signal()
        try coordinator.stop()
        XCTAssertEqual(processedChunkCount.value, 1)
    }

    private func chunk(sample: Float) -> AudioChunk {
        AudioChunk(
            pcm16kMonoFloat: [sample],
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: 1)
    }
}

private enum TestCaptureError: Error {
    case stopFailed
}

private final class FailingStartCapture: AudioCapture {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?
    let stopCount = LockedEventCounter()
    func requestPermissions() async -> Bool { true }
    func start() throws { throw TestCaptureError.stopFailed }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try permit.begin(sessionID: sessionID)
        try start()
    }
    func stop() throws { stopCount.increment() }
}

private final class TerminalStopCapture: AudioCapture, @unchecked Sendable {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?
    let stopCount = LockedEventCounter()
    func requestPermissions() async -> Bool { true }
    func start() throws {}
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try permit.begin(sessionID: sessionID)
    }
    func stop() throws {
        stopCount.increment()
        throw AudioCaptureTerminalStopError(underlying: TestCaptureError.stopFailed)
    }
}

private final class RecordingAudioCapture: AudioCapture {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?
    var chunkToEmitOnStop: AudioChunk?
    private(set) var didStart = false
    private(set) var didStop = false
    private(set) var lastPermitSessionID: UUID?
    private(set) var lastPermit: AudioCaptureStartPermit?

    func requestPermissions() async -> Bool { true }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        lastPermitSessionID = sessionID
        lastPermit = permit
        try permit.begin(sessionID: sessionID)
        try start()
        if permit.isCancelled {
            try stop()
            throw CancellationError()
        }
    }

    func start() throws {
        didStart = true
    }

    func stop() throws {
        didStop = true
        if let chunkToEmitOnStop { onChunk?(chunkToEmitOnStop) }
    }

    func emit(_ chunk: AudioChunk) {
        onChunk?(chunk)
    }
}

private final class AudioSampleRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float] = []

    var samples: [Float] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ sample: Float) {
        lock.lock()
        storage.append(sample)
        lock.unlock()
    }
}

private final class LockedEventCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}
