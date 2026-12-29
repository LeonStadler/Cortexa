import DictationOrchestrationCore
import Foundation
import SessionCore

/// Tracks live-insertion generations alongside the runtime's authoritative session state.
/// Callers must serialize every property read and mutation with the runtime session lock.
final class DictationLiveInsertionLifecycleCoordinator: @unchecked Sendable {
    private let sessionLock: NSLock
    private let sessionState: DictationSessionOwner
    private let liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator
    private let transcriptUpdates: LiveTranscriptUpdateCoordinator
    private var generationValue: UInt64 = 0

    init(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator,
        transcriptUpdates: LiveTranscriptUpdateCoordinator
    ) {
        self.sessionLock = sessionLock
        self.sessionState = sessionState
        self.liveTextDeliveryCoordinator = liveTextDeliveryCoordinator
        self.transcriptUpdates = transcriptUpdates
    }

    var currentGeneration: UInt64 {
        generationValue
    }

    func isGenerationCurrent(_ generation: UInt64) -> Bool {
        synchronized {
            generationValue == generation
        }
    }

    func currentWaitingStreamingSessionID() -> UUID? {
        synchronized {
            let session = sessionState.snapshot()
            guard session.state.isRunning,
                  session.mode == .streamingInsert,
                  liveTextDeliveryCoordinator.state.isWaitingForTarget
            else {
                return nil
            }
            return session.sessionID
        }
    }

    func isWaitingStreamingSessionCurrent(_ sessionID: UUID) -> Bool {
        synchronized {
            let session = sessionState.snapshot()
            return session.sessionID == sessionID
                && session.state.isRunning
                && session.mode == .streamingInsert
                && liveTextDeliveryCoordinator.state.isWaitingForTarget
        }
    }

    func configureTranscriptUpdates(stabilizer: StreamingCommitStabilizer) {
        transcriptUpdates.configure(generation: generationValue, stabilizer: stabilizer)
    }

    func resetTranscriptStabilizer() {
        synchronized {
            transcriptUpdates.resetStabilizer()
        }
    }

    /// Invalidates transcript updates synchronously. The runtime calls this while holding
    /// its session lock so generation changes remain atomic with session-state transitions.
    @discardableResult
    func invalidateTranscriptUpdates() -> UInt64 {
        precondition(generationValue < UInt64.max, "Live insertion generation exhausted")
        generationValue += 1
        transcriptUpdates.invalidate(to: generationValue)
        return generationValue
    }

    /// Schedule the actor-side invalidation only after the caller has released the session lock.
    @discardableResult
    func notifyInsertionCoordinatorAfterUnlock(
        _ coordinator: LiveInsertionCoordinator,
        invalidatedBefore generation: UInt64
    ) -> Task<Void, Never> {
        Task {
            await coordinator.invalidate(before: generation)
        }
    }

    private func synchronized<T>(_ body: () -> T) -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return body()
    }
}
