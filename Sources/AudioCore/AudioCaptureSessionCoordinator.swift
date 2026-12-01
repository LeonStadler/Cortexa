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

    public init(
        capture: AudioCapture,
        processingQueue: DispatchQueue,
        maximumBufferedFrames: Int
    ) {
        self.capture = capture
        self.dispatcher = BoundedAudioChunkDispatcher(
            processingQueue: processingQueue,
            maximumBufferedFrames: maximumBufferedFrames)
    }

    public func start(
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) throws {
        dispatcher.resetAfterDrain()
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
