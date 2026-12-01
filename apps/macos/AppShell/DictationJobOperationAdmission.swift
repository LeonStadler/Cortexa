import Foundation

/// Mutable admission state. Callers must serialize every access with the runtime session lock.
struct DictationJobOperationAdmission {
    private(set) var isAudioCleanupInProgress = false
    private(set) var deletionReservations: Set<UUID> = []

    mutating func beginAudioCleanup(
        canRun: Bool
    ) -> Bool {
        guard canRun, !isAudioCleanupInProgress, deletionReservations.isEmpty else {
            return false
        }
        isAudioCleanupInProgress = true
        return true
    }

    mutating func finishAudioCleanup() {
        isAudioCleanupInProgress = false
    }

    mutating func reserveDeletion(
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

    mutating func releaseDeletion(jobID: UUID) {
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
