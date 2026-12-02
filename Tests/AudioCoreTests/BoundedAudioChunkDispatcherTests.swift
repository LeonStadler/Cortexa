import ASRCore
import Foundation
import XCTest
@testable import AudioCore

final class BoundedAudioChunkDispatcherTests: XCTestCase {
    func testDispatchQueueCompatibilityInitializerPreservesQueuedDelivery() {
        let queue = DispatchQueue(label: "BoundedAudioChunkDispatcherTests.legacy-queue")
        let dispatcher = BoundedAudioChunkDispatcher(
            processingQueue: queue,
            maximumBufferedFrames: 8)
        let handled = LockedChunkRecorder()

        XCTAssertEqual(
            dispatcher.submit(
                AudioChunk(
                    pcm16kMonoFloat: [0.5],
                    sampleRate: 16_000,
                    channelCount: 1,
                    frameCount: 1),
                handle: handled.append,
                onOverflow: { XCTFail("The compatibility queue should accept this chunk.") }),
            .enqueued)
        dispatcher.drain()

        XCTAssertEqual(handled.samples, [0.5])
    }

    func testProcessesChunksInOrderAndDrainWaitsForCompletion() {
        let queue = AudioProcessingQueue(
            label: "BoundedAudioChunkDispatcherTests.order",
            qos: .userInitiated)
        let dispatcher = BoundedAudioChunkDispatcher(
            processingQueue: queue,
            maximumBufferedFrames: 8)
        let recorder = ChunkRecorder()

        XCTAssertEqual(
            dispatcher.submit(
                chunk(value: 1, frameCount: 1),
                handle: { recorder.append($0.frameCount) },
                onOverflow: {}),
            .enqueued)
        XCTAssertEqual(
            dispatcher.submit(
                chunk(value: 2, frameCount: 2),
                handle: { recorder.append($0.frameCount) },
                onOverflow: {}),
            .enqueued)

        dispatcher.drain()

        XCTAssertEqual(recorder.values, [1, 2])
        XCTAssertEqual(
            dispatcher.submit(chunk(value: 3, frameCount: 1), handle: { _ in }, onOverflow: {}),
            .enqueued)
        dispatcher.drain()
    }

    func testRejectsChunkWithInconsistentFrameCount() {
        let queue = AudioProcessingQueue(
            label: "BoundedAudioChunkDispatcherTests.invalid",
            qos: .userInitiated)
        let dispatcher = BoundedAudioChunkDispatcher(
            processingQueue: queue,
            maximumBufferedFrames: 8)

        XCTAssertEqual(
            dispatcher.submit(
                AudioChunk(
                    pcm16kMonoFloat: [0.5], sampleRate: 16_000, channelCount: 1, frameCount: 2),
                handle: { _ in XCTFail("Invalid chunks must not be processed.") },
                onOverflow: { XCTFail("Invalid chunks are not queue overflows.") }),
            .invalidChunk)
        dispatcher.drain()
    }

    func testOverflowStopsFurtherSubmissionsUntilResetAndSignalsOnce() {
        let queue = AudioProcessingQueue(
            label: "BoundedAudioChunkDispatcherTests.overflow",
            qos: .userInitiated)
        let dispatcher = BoundedAudioChunkDispatcher(
            processingQueue: queue,
            maximumBufferedFrames: 2)
        let handlerStarted = DispatchSemaphore(value: 0)
        let allowHandlerToFinish = DispatchSemaphore(value: 0)
        let overflowCount = LockedCounter()

        XCTAssertEqual(
            dispatcher.submit(
                chunk(value: 1, frameCount: 1),
                handle: { _ in
                    handlerStarted.signal()
                    allowHandlerToFinish.wait()
                },
                onOverflow: { overflowCount.increment() }),
            .enqueued)
        XCTAssertEqual(handlerStarted.wait(timeout: .now() + 2), .success)

        XCTAssertEqual(
            dispatcher.submit(
                chunk(value: 2, frameCount: 2),
                handle: { _ in },
                onOverflow: { overflowCount.increment() }),
            .overloaded)
        XCTAssertEqual(
            dispatcher.submit(
                chunk(value: 3, frameCount: 1),
                handle: { _ in },
                onOverflow: { overflowCount.increment() }),
            .closed)
        XCTAssertEqual(overflowCount.value, 1)

        allowHandlerToFinish.signal()
        dispatcher.resetAfterDrain()

        XCTAssertEqual(
            dispatcher.submit(chunk(value: 4, frameCount: 1), handle: { _ in }, onOverflow: {}),
            .enqueued)
        dispatcher.drain()
    }

    private func chunk(value: Int, frameCount: Int) -> AudioChunk {
        AudioChunk(
            pcm16kMonoFloat: Array(repeating: Float(value), count: frameCount),
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: frameCount)
    }
}

private final class LockedChunkRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSamples: [Float] = []

    var samples: [Float] {
        lock.lock()
        defer { lock.unlock() }
        return storedSamples
    }

    func append(_ chunk: AudioChunk) {
        lock.lock()
        storedSamples.append(contentsOf: chunk.pcm16kMonoFloat)
        lock.unlock()
    }
}

private final class ChunkRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []

    var values: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ value: Int) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }
}

private final class LockedCounter: @unchecked Sendable {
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
