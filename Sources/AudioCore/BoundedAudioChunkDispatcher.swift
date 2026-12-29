import ASRCore
import Foundation

public enum AudioChunkDispatchResult: Equatable, Sendable {
    case enqueued
    case overloaded
    case closed
    case invalidChunk
}

/// Tracks normalized samples accepted by capture until their journal checkpoint succeeds.
/// A budget instance belongs to one recording session and must not be reused.
public final class PCMJournalSampleBudget: @unchecked Sendable {
    public let maximumSamples: Int
    private let lock = NSLock()
    private var acceptedButUnconfirmedSamples = 0
    private var isFailed = false

    public init(maximumSamples: Int) {
        precondition(maximumSamples > 0)
        self.maximumSamples = maximumSamples
    }

    public var outstandingSamples: Int {
        lock.lock()
        defer { lock.unlock() }
        return acceptedButUnconfirmedSamples
    }

    /// Reserves before the capture chunk is accepted. This performs no storage work.
    public func reserve(_ sampleCount: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFailed, sampleCount > 0,
              sampleCount <= maximumSamples - acceptedButUnconfirmedSamples else { return false }
        acceptedButUnconfirmedSamples += sampleCount
        return true
    }

    /// Call only after the journal checkpoint handler has returned successfully.
    public func confirm(_ sampleCount: Int) {
        lock.lock()
        precondition(sampleCount >= 0 && sampleCount <= acceptedButUnconfirmedSamples)
        acceptedButUnconfirmedSamples -= sampleCount
        lock.unlock()
    }

    /// Latches storage failure and rejects all future reservations for this session.
    public func fail() {
        lock.lock()
        isFailed = true
        lock.unlock()
    }

}

/// Schedules normalized audio chunks without blocking the capture callback and bounds queued audio.
public final class BoundedAudioChunkDispatcher: @unchecked Sendable {
    public typealias ChunkHandler = @Sendable (AudioChunk) -> Void
    public typealias OverflowHandler = @Sendable () -> Void

    private let processingQueue: AudioProcessingQueue
    private let maximumBufferedFrames: Int
    private var sampleBudget: PCMJournalSampleBudget?
    private let lock = NSLock()
    private var pendingFrames = 0
    private var isAccepting = true

    public convenience init(processingQueue: AudioProcessingQueue, maximumBufferedFrames: Int) {
        self.init(processingQueue: processingQueue, maximumBufferedFrames: maximumBufferedFrames, sampleBudget: nil)
    }

    /// Compatibility initializer. New clients should pass an `AudioProcessingQueue` owner.
    public convenience init(processingQueue: DispatchQueue, maximumBufferedFrames: Int) {
        self.init(
            processingQueue: AudioProcessingQueue(wrapping: processingQueue),
            maximumBufferedFrames: maximumBufferedFrames)
    }

    public init(
        processingQueue: AudioProcessingQueue,
        maximumBufferedFrames: Int,
        sampleBudget: PCMJournalSampleBudget?
    ) {
        precondition(maximumBufferedFrames > 0)
        self.processingQueue = processingQueue
        self.maximumBufferedFrames = maximumBufferedFrames
        self.sampleBudget = sampleBudget
    }

    /// Compatibility initializer. New clients should pass an `AudioProcessingQueue` owner.
    public convenience init(
        processingQueue: DispatchQueue,
        maximumBufferedFrames: Int,
        sampleBudget: PCMJournalSampleBudget?
    ) {
        self.init(
            processingQueue: AudioProcessingQueue(wrapping: processingQueue),
            maximumBufferedFrames: maximumBufferedFrames,
            sampleBudget: sampleBudget)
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
        guard chunk.frameCount <= maximumBufferedFrames - pendingFrames,
              sampleBudget?.reserve(chunk.frameCount) ?? true else {
            isAccepting = false
            lock.unlock()
            onOverflow()
            return .overloaded
        }
        pendingFrames += chunk.frameCount
        // Admission and enqueue must share the same ordering boundary. Otherwise
        // a second producer can enqueue first after this producer releases the lock.
        processingQueue.enqueue { [self] in
            handle(chunk)
            complete(frameCount: chunk.frameCount)
        }
        lock.unlock()
        return .enqueued
    }

    /// Waits for queued audio to finish. Call only after submissions have stopped.
    public func drain() {
        processingQueue.drain()
    }

    /// Asynchronously waits for all chunks submitted before this call to finish.
    /// Call only after submissions have stopped.
    public func drainAsync() async {
        await processingQueue.waitUntilIdle()
    }

    /// Reopens an overloaded dispatcher after the owning capture session has fully stopped.
    public func resetAfterDrain() {
        drain()
        lock.lock()
        precondition(pendingFrames == 0)
        isAccepting = true
        lock.unlock()
    }

    public func replaceSampleBudgetAfterDrain(_ sampleBudget: PCMJournalSampleBudget?) {
        drain()
        lock.lock()
        precondition(pendingFrames == 0)
        self.sampleBudget = sampleBudget
        lock.unlock()
    }

    private func complete(frameCount: Int) {
        lock.lock()
        pendingFrames -= frameCount
        lock.unlock()
    }
}
