import Foundation
import SessionCore

struct DictationSessionAbortOperations: Sendable {
    let admitAbort: @Sendable (UUID?, SessionAbortAdmissionCondition) -> SessionAbortAdmissionToken?
    let abortStillOwnsSession: @Sendable (SessionAbortAdmissionToken) -> Bool
    let clearAbortAdmission: @Sendable (SessionAbortAdmissionToken) -> Void
    let invalidateLiveInsertion: @Sendable () -> Void
    let waitForInsertion: @Sendable () async -> Void
    let currentSoundFeedback: @Sendable () -> SoundFeedbackConfiguration?
    let markFailed: @Sendable (UUID, String) -> Void
    let persistFailed: @Sendable (UUID, String) throws -> Void
    let cancelSpeech: @Sendable (UUID) -> Void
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
        await performAbort(
            reason: reason,
            requiredActiveSession: requiredActiveSession,
            condition: .abortableSession)
    }

    /// Stop owns the session after entering finalization; only its own failure path may
    /// abort from that state, and it remains bound to the exact session that failed.
    func abortAfterStopFailure(reason: String, sessionID: UUID) async {
        await performAbort(
            reason: reason,
            requiredActiveSession: sessionID,
            condition: .currentSession)
    }

    private func performAbort(
        reason: String,
        requiredActiveSession: UUID?,
        condition: SessionAbortAdmissionCondition
    ) async {
        guard let admission = operations.admitAbort(requiredActiveSession, condition) else { return }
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
        operations.cancelSpeech(sessionID)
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
