import ASRCore
import Foundation
import XCTest
@testable import AudioCore

final class AudioCaptureSessionCoordinatorTests: XCTestCase {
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

private final class RecordingAudioCapture: AudioCapture {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: ((AudioInterruptionEvent) -> Void)?
    var chunkToEmitOnStop: AudioChunk?
    private(set) var didStart = false
    private(set) var didStop = false

    func requestPermissions() async -> Bool { true }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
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
