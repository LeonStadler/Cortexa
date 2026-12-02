import ASRCore
import Foundation

/// Owns capture callback wiring and bounded handoff into the serial audio-processing queue.
/// Session policy stays with the caller; this type only preserves chunk order and drain semantics.
public final class AudioCaptureSessionCoordinator: @unchecked Sendable {
    public typealias ChunkHandler = BoundedAudioChunkDispatcher.ChunkHandler
    public typealias EventHandler = @Sendable () -> Void
    public typealias InterruptionHandler = @Sendable (AudioInterruptionEvent) -> Void

    private let capture: AudioCapture
    private let dispatcher: BoundedAudioChunkDispatcher
    private let initialSampleBudget: PCMJournalSampleBudget?

    public convenience init(capture: AudioCapture, processingQueue: AudioProcessingQueue, maximumBufferedFrames: Int) {
        self.init(
            capture: capture,
            processingQueue: processingQueue,
            maximumBufferedFrames: maximumBufferedFrames,
            sampleBudget: nil)
    }

    /// Compatibility initializer. New clients should pass an `AudioProcessingQueue` owner.
    public convenience init(
        capture: AudioCapture,
        processingQueue: DispatchQueue,
        maximumBufferedFrames: Int
    ) {
        self.init(
            capture: capture,
            processingQueue: AudioProcessingQueue(wrapping: processingQueue),
            maximumBufferedFrames: maximumBufferedFrames)
    }

    public init(
        capture: AudioCapture,
        processingQueue: AudioProcessingQueue,
        maximumBufferedFrames: Int,
        sampleBudget: PCMJournalSampleBudget?
    ) {
        self.capture = capture
        self.initialSampleBudget = sampleBudget
        self.dispatcher = BoundedAudioChunkDispatcher(
            processingQueue: processingQueue,
            maximumBufferedFrames: maximumBufferedFrames,
            sampleBudget: sampleBudget)
    }

    /// Compatibility initializer. New clients should pass an `AudioProcessingQueue` owner.
    public convenience init(
        capture: AudioCapture,
        processingQueue: DispatchQueue,
        maximumBufferedFrames: Int,
        sampleBudget: PCMJournalSampleBudget?
    ) {
        self.init(
            capture: capture,
            processingQueue: AudioProcessingQueue(wrapping: processingQueue),
            maximumBufferedFrames: maximumBufferedFrames,
            sampleBudget: sampleBudget)
    }

    public func start(
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) throws {
        dispatcher.resetAfterDrain()
        dispatcher.replaceSampleBudgetAfterDrain(initialSampleBudget)
        try startCapture(
            handleChunk: handleChunk,
            onOverflow: onOverflow,
            onInvalidChunk: onInvalidChunk,
            onInterruption: onInterruption)
    }

    public func start(
        sampleBudget: PCMJournalSampleBudget,
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) throws {
        dispatcher.resetAfterDrain()
        dispatcher.replaceSampleBudgetAfterDrain(sampleBudget)
        try startCapture(
            handleChunk: handleChunk,
            onOverflow: onOverflow,
            onInvalidChunk: onInvalidChunk,
            onInterruption: onInterruption)
    }

    private func startCapture(
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) throws {
        capture.onChunk = { [weak self] chunk in
            guard let self else { return }
            let result = self.dispatcher.submit(
                chunk,
                handle: handleChunk,
                onOverflow: onOverflow)
            if result == .invalidChunk {
                onInvalidChunk()
            }
        }
        capture.onInterruption = onInterruption
        try capture.start()
    }

    /// Capture may synchronously deliver its converter tail while stopping; drain after it returns.
    public func stop() throws {
        defer { dispatcher.drain() }
        try capture.stop()
    }

    /// Stops capture and asynchronously drains all chunks, including a converter tail emitted by `stop()`.
    public func stopAndDrain() async throws {
        do {
            try capture.stop()
        } catch {
            await dispatcher.drainAsync()
            throw error
        }
        await dispatcher.drainAsync()
    }
}
