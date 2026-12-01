import ASRCore
import Foundation

public enum AudioChunkDispatchResult: Equatable, Sendable {
    case enqueued
    case overloaded
    case closed
    case invalidChunk
}

/// Schedules normalized audio chunks without blocking the capture callback and bounds queued audio.
public final class BoundedAudioChunkDispatcher: @unchecked Sendable {
    public typealias ChunkHandler = @Sendable (AudioChunk) -> Void
    public typealias OverflowHandler = @Sendable () -> Void

    private let processingQueue: DispatchQueue
    private let maximumBufferedFrames: Int
    private let lock = NSLock()
    private var pendingFrames = 0
    private var isAccepting = true

    public init(processingQueue: DispatchQueue, maximumBufferedFrames: Int) {
        precondition(maximumBufferedFrames > 0)
        self.processingQueue = processingQueue
        self.maximumBufferedFrames = maximumBufferedFrames
    }

    @discardableResult
    public func submit(
        _ chunk: AudioChunk,
        handle: @escaping ChunkHandler,
        onOverflow: @escaping OverflowHandler
    ) -> AudioChunkDispatchResult {
        guard chunk.frameCount > 0,
              chunk.frameCount == chunk.pcm16kMonoFloat.count else {
            return .invalidChunk
        }

        lock.lock()
        guard isAccepting else {
            lock.unlock()
            return .closed
        }
        guard chunk.frameCount <= maximumBufferedFrames - pendingFrames else {
            isAccepting = false
            lock.unlock()
            onOverflow()
            return .overloaded
        }
        pendingFrames += chunk.frameCount
        lock.unlock()

        processingQueue.async { [self] in
            handle(chunk)
            complete(frameCount: chunk.frameCount)
        }
        return .enqueued
    }

    /// Waits for queued audio to finish. Call only after submissions have stopped.
    public func drain() {
        processingQueue.sync {}
    }

    /// Asynchronously waits for all chunks submitted before this call to finish.
    /// Call only after submissions have stopped.
    public func drainAsync() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            processingQueue.async {
                continuation.resume()
            }
        }
    }

    /// Reopens an overloaded dispatcher after the owning capture session has fully stopped.
    public func resetAfterDrain() {
        drain()
        lock.lock()
        precondition(pendingFrames == 0)
        isAccepting = true
        lock.unlock()
    }

    private func complete(frameCount: Int) {
        lock.lock()
        pendingFrames -= frameCount
        lock.unlock()
    }
}
