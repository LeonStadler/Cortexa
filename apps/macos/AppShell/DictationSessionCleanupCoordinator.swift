import Foundation

struct DictationSessionCleanupOperations {
    let claimCleanup: (UUID) -> Bool
    let publishDebug: (String) -> Void
    let stopAudioCapture: () async throws -> Void
    let waitForProcessingQueue: () async -> Void
    let registerJournalFinish: (UUID) -> Void
    let resetSessionState: (UUID) -> UInt64?
    let endAIProcessingSession: (UUID) -> Void
    let resetLiveAIResilience: () -> Void
    let cancelStartTask: (UUID) -> Void
    let cancelPendingStreamingInsertion: () -> Void
    let invalidateLiveInsertion: (UInt64) -> Void
    let cancelStreamingAndWait: (UUID) async -> Void
    let resumePausedPlayback: () -> Void
    let resetTranscriptStabilizer: () -> Void
    let publishSessionActivity: (Bool) -> Void
    let scheduleRuntimeUnload: () -> Void
    let releaseCleanup: (UUID) -> Void
    let publishDiagnostic: (String) -> Void
}

/// Owns the ordered resource cleanup after the lifecycle owner admits cleanup.
struct DictationSessionCleanupCoordinator {
    private let operations: DictationSessionCleanupOperations

    init(operations: DictationSessionCleanupOperations) {
        self.operations = operations
    }

    @discardableResult
    nonisolated(nonsending) func cleanup(sessionID: UUID) async -> Bool {
        guard operations.claimCleanup(sessionID) else { return false }
        operations.publishDebug("dictation.cleanup.begin")
        do {
            try await operations.stopAudioCapture()
        } catch {
            operations.publishDiagnostic(
                "Audioaufnahme konnte beim Aufräumen nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
        }

        await operations.waitForProcessingQueue()
        operations.registerJournalFinish(sessionID)

        guard let generation = operations.resetSessionState(sessionID) else {
            operations.endAIProcessingSession(sessionID)
            operations.releaseCleanup(sessionID)
            return false
        }

        operations.endAIProcessingSession(sessionID)
        operations.resetLiveAIResilience()
        operations.cancelStartTask(sessionID)
        operations.cancelPendingStreamingInsertion()
        operations.invalidateLiveInsertion(generation)
        await operations.cancelStreamingAndWait(sessionID)
        operations.resumePausedPlayback()
        operations.resetTranscriptStabilizer()
        operations.publishSessionActivity(false)
        operations.scheduleRuntimeUnload()
        operations.releaseCleanup(sessionID)
        operations.publishDebug("dictation.cleanup.end")
        return true
    }
}
