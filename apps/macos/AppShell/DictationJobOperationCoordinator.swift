import Foundation

/// Keeps cleanup, deletion, and reprocessing admission atomic with the runtime's session state.
/// Storage and inference work are started only after the admission decision is made.
final class DictationJobOperationCoordinator: @unchecked Sendable {
    private let sessionLock: NSLock
    private let sessionState: DictationSessionOwner
    private let admission = DictationJobOperationAdmission()
    private let activeJobID: @Sendable () -> UUID?
    private let activeReprocessJobID: @Sendable () -> UUID?
    private let startReprocessing: @Sendable (ReprocessingRequest) -> Task<Void, Error>?

    init(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        activeJobID: @escaping @Sendable () -> UUID?,
        activeReprocessJobID: @escaping @Sendable () -> UUID?,
        startReprocessing: @escaping @Sendable (ReprocessingRequest) -> Task<Void, Error>?
    ) {
        self.sessionLock = sessionLock
        self.sessionState = sessionState
        self.activeJobID = activeJobID
        self.activeReprocessJobID = activeReprocessJobID
        self.startReprocessing = startReprocessing
    }

    /// Read only from a caller that already owns `sessionLock`.
    var audioCleanupReservationIsActiveWhileSessionLocked: Bool {
        admission.hasAudioCleanupReservation
    }

    func reserveAudioCleanup() -> Bool {
        withSessionLock {
            let session = sessionState.snapshot()
            return admission.beginAudioCleanup(
                canRun: !session.state.isRunning
                    && !session.state.isStarting
                    && activeJobID() == nil
                    && activeReprocessJobID() == nil)
        }
    }

    func releaseAudioCleanup() {
        withSessionLock { admission.finishAudioCleanup() }
    }

    func reserveDeletion(jobID: UUID) -> Bool {
        withSessionLock {
            admission.reserveDeletion(
                jobID: jobID,
                activeJobID: activeJobID(),
                activeReprocessJobID: activeReprocessJobID())
        }
    }

    func releaseDeletion(jobID: UUID) {
        withSessionLock { admission.releaseDeletion(jobID: jobID) }
    }

    func startReprocessingIfAllowed(_ request: ReprocessingRequest) -> Task<Void, Error>? {
        withSessionLock {
            let session = sessionState.snapshot()
            guard admission.canStartReprocessing(
                jobID: request.jobID,
                activeJobID: activeJobID(),
                activeReprocessJobID: activeReprocessJobID(),
                runtimeIsBusy: session.state.isStarting || session.state.isRunning)
            else {
                return nil
            }
            return startReprocessing(request)
        }
    }

    private func withSessionLock<T>(_ work: () throws -> T) rethrows -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return try work()
    }
}
