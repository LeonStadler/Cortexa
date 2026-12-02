import Foundation
import SessionCore

struct DictationSessionAbortOperations: Sendable {
    let admitAbort: @Sendable (UUID?) -> SessionAbortAdmissionToken?
    let abortStillOwnsSession: @Sendable (SessionAbortAdmissionToken) -> Bool
    let clearAbortAdmission: @Sendable (SessionAbortAdmissionToken) -> Void
    let invalidateLiveInsertion: @Sendable () -> Void
    let waitForInsertion: @Sendable () async -> Void
    let currentSoundFeedback: @Sendable () -> SoundFeedbackConfiguration?
    let markFailed: @Sendable (UUID, String) -> Void
    let persistFailed: @Sendable (UUID, String) throws -> Void
    let cancelSpeech: @Sendable () -> Void
    let publishErrorStatus: @Sendable (UUID) -> Void
    let cleanupSession: @Sendable (UUID) async -> Bool
    let finishJournal: @Sendable (UUID) -> Void
    let publishDiagnostic: @Sendable (String) -> Void
    let playFailureSound: @Sendable (SoundFeedbackConfiguration?) -> Void
}

/// Owns failure-abort admission, durable error recording, and cleanup ordering.
struct DictationSessionAbortCoordinator: Sendable {
    private let operations: DictationSessionAbortOperations

    init(operations: DictationSessionAbortOperations) {
        self.operations = operations
    }

    func abort(reason: String, requiredActiveSession: UUID?) async {
        guard let admission = operations.admitAbort(requiredActiveSession) else { return }
        let sessionID = admission.sessionID
        operations.invalidateLiveInsertion()
        await operations.waitForInsertion()

        guard operations.abortStillOwnsSession(admission) else {
            operations.clearAbortAdmission(admission)
            return
        }

        let feedback = operations.currentSoundFeedback()
        operations.markFailed(sessionID, reason)
        do {
            try operations.persistFailed(sessionID, reason)
        } catch {
            operations.publishDiagnostic(
                "Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        operations.cancelSpeech()
        operations.publishErrorStatus(sessionID)

        guard await operations.cleanupSession(sessionID) else {
            operations.clearAbortAdmission(admission)
            return
        }
        operations.finishJournal(sessionID)
        operations.publishDiagnostic(reason)
        operations.playFailureSound(feedback)
        operations.clearAbortAdmission(admission)
    }
}
