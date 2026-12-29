import Foundation
import SessionCore

enum DictationSessionStartAdmission: Sendable {
    case rejected(String)
    case accepted(sessionID: UUID, reprocessingTask: Task<Void, Error>?)
}

struct DictationSessionStartAdmissionOperations: Sendable {
    let hasBlockingOperation: @Sendable () -> Bool
    let reserveCaptureStart: @Sendable (UUID) -> Bool
    let releaseCaptureStart: @Sendable (UUID) -> Void
    let beginAIProcessingSession: @Sendable (UUID) -> Bool
    let endAIProcessingSession: @Sendable (UUID) -> Void
    let applyStartRequested: @Sendable (UUID, SessionMode) -> SessionEventDisposition
    let invalidateASRCallbacks: @Sendable (UUID) -> Void
    let beginSessionStatus: @Sendable (UUID) -> Void
    let currentReprocessingTask: @Sendable () -> Task<Void, Error>?
}

/// Admits a new session atomically against the runtime's shared session lock.
struct DictationSessionStartAdmissionCoordinator: Sendable {
    private let sessionLock: NSLock
    private let sessionState: DictationSessionOwner
    private let operations: DictationSessionStartAdmissionOperations

    init(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        operations: DictationSessionStartAdmissionOperations
    ) {
        self.sessionLock = sessionLock
        self.sessionState = sessionState
        self.operations = operations
    }

    func admit(options: DictationStartOptions) -> DictationSessionStartAdmission {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        let sessionSnapshot = sessionState.snapshot()
        if operations.hasBlockingOperation() {
            return .rejected("Die lokale Wiederherstellung wird noch vorbereitet. Bitte kurz warten.")
        }
        if sessionSnapshot.state.isRunning {
            return .rejected(DictationRuntimeError.alreadyRunning.localizedDescription)
        }
        if sessionSnapshot.state.isStarting {
            return .rejected("Diktat startet bereits.")
        }

        let sessionID = UUID()
        let mode: SessionMode = options.mode == .streaming ? .streamingInsert : .finalizeInsert
        guard operations.reserveCaptureStart(sessionID) else {
            return .rejected("Eine vorherige Audioaufnahme wird noch abgeschlossen.")
        }
        guard operations.beginAIProcessingSession(sessionID) else {
            operations.releaseCaptureStart(sessionID)
            return .rejected("Eine vorherige AI-Verarbeitungssitzung wird noch abgeschlossen.")
        }
        guard operations.applyStartRequested(sessionID, mode) == .applied else {
            operations.endAIProcessingSession(sessionID)
            operations.releaseCaptureStart(sessionID)
            return .rejected("Diktat kann aufgrund eines ungültigen Sitzungszustands nicht gestartet werden.")
        }

        // Keep invalidation under the same lock as session admission. Otherwise a
        // cancelled start could invalidate callbacks belonging to a newer session.
        operations.invalidateASRCallbacks(sessionID)
        operations.beginSessionStatus(sessionID)
        return .accepted(
            sessionID: sessionID,
            reprocessingTask: operations.currentReprocessingTask())
    }
}
