import Foundation

/// Owns the admission state for cleanup, deletion, and reprocessing.
///
/// The runtime session lock is the synchronization boundary. Callers must serialize every
/// access with that lock so admission checks stay atomic with session and active-job state.
final class DictationJobOperationAdmission {
    private var isAudioCleanupInProgress = false
    private var deletionReservations: Set<UUID> = []

    var hasAudioCleanupReservation: Bool {
        isAudioCleanupInProgress
    }

    func beginAudioCleanup(
        canRun: Bool
    ) -> Bool {
        guard canRun, !isAudioCleanupInProgress, deletionReservations.isEmpty else {
            return false
        }
        isAudioCleanupInProgress = true
        return true
    }

    func finishAudioCleanup() {
        isAudioCleanupInProgress = false
    }

    func reserveDeletion(
        jobID: UUID,
        activeJobID: UUID?,
        activeReprocessJobID: UUID?
    ) -> Bool {
        guard !isAudioCleanupInProgress,
              activeJobID != jobID,
              activeReprocessJobID != jobID,
              !deletionReservations.contains(jobID)
        else {
            return false
        }
        deletionReservations.insert(jobID)
        return true
    }

    func releaseDeletion(jobID: UUID) {
        deletionReservations.remove(jobID)
    }

    func canStartReprocessing(
        jobID: UUID,
        activeJobID: UUID?,
        activeReprocessJobID: UUID?,
        runtimeIsBusy: Bool
    ) -> Bool {
        !isAudioCleanupInProgress
            && !deletionReservations.contains(jobID)
            && activeReprocessJobID == nil
            && activeJobID == nil
            && !runtimeIsBusy
    }
}
