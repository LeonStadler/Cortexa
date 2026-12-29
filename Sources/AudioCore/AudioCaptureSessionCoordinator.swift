import ASRCore
import Foundation

/// Coordinates callback ownership across all sessions using the same capture.
private final class CaptureOwnership: @unchecked Sendable {
    final class Owner: Sendable {}

    private final class Entry {
        weak var capture: AnyObject?
        let owner: Owner

        init(capture: AudioCapture, owner: Owner) {
            self.capture = capture
            self.owner = owner
        }
    }

    static let shared = CaptureOwnership()
    private let lock = NSLock()
    private var owners: [ObjectIdentifier: Entry] = [:]

    func acquire(_ capture: AudioCapture, owner: Owner) throws {
        try lock.withLock {
            owners = owners.filter { $0.value.capture != nil }
            let key = ObjectIdentifier(capture)
            guard owners[key] == nil else { throw AudioCaptureOwnershipError.alreadyOwned }
            owners[key] = Entry(capture: capture, owner: owner)
        }
    }

    func release(_ capture: AudioCapture, owner: Owner) {
        lock.withLock {
            let key = ObjectIdentifier(capture)
            if owners[key]?.owner === owner { owners.removeValue(forKey: key) }
        }
    }
}

public enum AudioCaptureOwnershipError: Error {
    case alreadyOwned
}

/// Capture stopped, but its final audio could not be drained completely.
public struct AudioCaptureTerminalStopError: LocalizedError {
    public let underlying: Error

    public init(underlying: Error) {
        self.underlying = underlying
    }

    public var errorDescription: String? { underlying.localizedDescription }
}

/// Owns capture callback wiring and bounded handoff into the serial audio-processing queue.
/// Session policy stays with the caller; this type only preserves chunk order and drain semantics.
public final class AudioCaptureSessionCoordinator: @unchecked Sendable {
    public typealias ChunkHandler = BoundedAudioChunkDispatcher.ChunkHandler
    public typealias EventHandler = @Sendable () -> Void
    public typealias InterruptionHandler = @Sendable (AudioInterruptionEvent) -> Void

    private let capture: AudioCapture
    private let owner = CaptureOwnership.Owner()
    private let operationLock = NSCondition()
    private let stopLock = NSLock()
    private var ownsCapture = false
    private var hasStopped = false
    private var startingPermit: AudioCaptureStartPermit?
    private var startInProgress = false
    private var stopInProgress = false
    private var stopFailure: Error?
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
        try startOwnedCapture(
            sampleBudget: initialSampleBudget,
            permit: AudioCaptureStartPermit(sessionID: UUID()),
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
        try startOwnedCapture(
            sampleBudget: sampleBudget,
            permit: AudioCaptureStartPermit(sessionID: UUID()),
            handleChunk: handleChunk,
            onOverflow: onOverflow,
            onInvalidChunk: onInvalidChunk,
            onInterruption: onInterruption)
    }

    /// Uses the dictation session identity for the underlying capture permit.
    public func start(
        sampleBudget: PCMJournalSampleBudget,
        permit: AudioCaptureStartPermit,
        sessionID: UUID,
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) throws {
        guard permit.sessionID == sessionID else { throw AudioCaptureStartPermitError.wrongSession }
        try startOwnedCapture(
            sampleBudget: sampleBudget,
            permit: permit,
            handleChunk: handleChunk,
            onOverflow: onOverflow,
            onInvalidChunk: onInvalidChunk,
            onInterruption: onInterruption)
    }

    private func startOwnedCapture(
        sampleBudget: PCMJournalSampleBudget?,
        permit: AudioCaptureStartPermit,
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) throws {
        try operationLock.withLock {
            try CaptureOwnership.shared.acquire(capture, owner: owner)
            stopFailure = nil
            hasStopped = false
            ownsCapture = true
            startInProgress = true
            startingPermit = permit
            dispatcher.resetAfterDrain()
            dispatcher.replaceSampleBudgetAfterDrain(sampleBudget)
            configureCapture(
                handleChunk: handleChunk, onOverflow: onOverflow,
                onInvalidChunk: onInvalidChunk, onInterruption: onInterruption)
        }
        do {
            try capture.start(permit: permit, sessionID: permit.sessionID)
            finishStarting(failed: false)
        } catch {
            finishStarting(failed: true)
            throw error
        }
    }

    private func finishStarting(failed: Bool) {
        operationLock.withLock {
            startInProgress = false
            startingPermit = nil
            if failed && !stopInProgress {
                ownsCapture = false
                CaptureOwnership.shared.release(capture, owner: owner)
            }
            operationLock.broadcast()
        }
    }

    private func configureCapture(
        handleChunk: @escaping ChunkHandler,
        onOverflow: @escaping EventHandler,
        onInvalidChunk: @escaping EventHandler,
        onInterruption: @escaping InterruptionHandler
    ) {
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
    }

    /// Capture may synchronously deliver its converter tail while stopping; drain after it returns.
    public func stop() throws {
        try stopLock.withLock { try stopSerially() }
    }

    private func stopSerially() throws {
        let shouldDrain = operationLock.withLock {
            if hasStopped { return false }
            guard ownsCapture else { return false }
            stopInProgress = true
            startingPermit?.cancel()
            return true
        }
        guard shouldDrain else { return }
        do {
            try capture.stop()
        } catch {
            if !(error is AudioCaptureTerminalStopError) {
                operationLock.withLock { stopInProgress = false }
                throw error
            }
            stopFailure = error
        }
        operationLock.lock()
        while startInProgress { operationLock.wait() }
        hasStopped = true
        operationLock.unlock()
        dispatcher.drain()
        try operationLock.withLock {
            stopInProgress = false
            ownsCapture = false
            CaptureOwnership.shared.release(capture, owner: owner)
            if let stopFailure { throw stopFailure }
        }
    }

    /// Stops capture and asynchronously drains all chunks, including a converter tail emitted by `stop()`.
    public func stopAndDrain() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    try stop()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

}
