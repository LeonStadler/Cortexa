import Foundation
import SessionCore

/// Tracks live-insertion generations alongside the runtime's authoritative session state.
/// Callers must serialize every property read and mutation with the runtime session lock.
final class DictationLiveInsertionLifecycleCoordinator: @unchecked Sendable {
    private let transcriptUpdates: LiveTranscriptUpdateCoordinator
    private var generationValue: UInt64 = 0

    init(transcriptUpdates: LiveTranscriptUpdateCoordinator) {
        self.transcriptUpdates = transcriptUpdates
    }

    var currentGeneration: UInt64 {
        generationValue
    }

    func configureTranscriptUpdates(stabilizer: StreamingCommitStabilizer) {
        transcriptUpdates.configure(generation: generationValue, stabilizer: stabilizer)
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
}
