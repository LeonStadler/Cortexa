import Foundation
import SessionCore

/// Binds app-specific execution context to the shared synchronous session owner.
///
/// `SynchronizedSessionState` owns ordered state transitions and abort admission. Context
/// access uses its snapshot projection so the attempt and lifecycle state share one lock.
/// Projection closures must remain short and must not invoke callbacks, wait, or perform I/O.
/// When the runtime session lock is also needed, acquire it before entering that projection.
final class DictationSessionOwner: @unchecked Sendable {
    private let synchronizedState = SynchronizedSessionState()
    private var context: ActiveDictationSessionContext?

    func handle(_ event: SessionEvent) -> SessionEventDisposition {
        synchronizedState.handle(event)
    }

    func handle(_ event: SessionEvent, forSessionID sessionID: UUID) -> SessionEventDisposition {
        synchronizedState.handle(event, forSessionID: sessionID)
    }

    func requestStart(sessionID: UUID, mode: SessionMode) -> SessionEventDisposition {
        synchronizedState.handle(.startRequested(sessionID: sessionID, mode: mode))
    }

    func requestStop(sessionID: UUID) -> SessionEventDisposition {
        synchronizedState.requestStop(sessionID: sessionID)
    }

    func requestCancellation(sessionID: UUID) -> SessionEventDisposition {
        synchronizedState.handle(.cancelRequested(sessionID: sessionID), forSessionID: sessionID)
    }

    func fail(sessionID: UUID, reason: String) -> SessionEventDisposition {
        synchronizedState.handle(
            .sessionFailed(sessionID: sessionID, reason: reason),
            forSessionID: sessionID)
    }

    func beginStopFailureRecovery(sessionID: UUID, reason: String) -> SessionEventDisposition {
        synchronizedState.beginStopFailureRecovery(sessionID: sessionID, reason: reason)
    }

    func resolveMode(sessionID: UUID, mode: SessionMode) -> SessionEventDisposition {
        synchronizedState.handle(.modeResolved(sessionID: sessionID, mode: mode), forSessionID: sessionID)
    }

    func updatePermission(sessionID: UUID, granted: Bool) -> SessionEventDisposition {
        synchronizedState.handle(.permissionChanged(sessionID: sessionID, granted: granted), forSessionID: sessionID)
    }

    func setTargetAvailability(sessionID: UUID, bindingID: UUID?) -> SessionEventDisposition {
        synchronizedState.handle(
            .targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID),
            forSessionID: sessionID)
    }

    func completeDelivery(sessionID: UUID, operationID: UUID) -> SessionEventDisposition {
        synchronizedState.handle(
            .insertSucceeded(sessionID: sessionID, operationID: operationID),
            forSessionID: sessionID)
    }

    func failDelivery(sessionID: UUID, operationID: UUID, reason: String) -> SessionEventDisposition {
        synchronizedState.handle(
            .insertFailed(sessionID: sessionID, operationID: operationID, reason: reason),
            forSessionID: sessionID)
    }

    func markRecordingStarted(sessionID: UUID) -> SessionEventDisposition {
        synchronizedState.handle(.recordingStarted(sessionID: sessionID), forSessionID: sessionID)
    }

    func recordAudioChunk(sessionID: UUID) -> SessionEventDisposition {
        synchronizedState.handle(.audioChunk(sessionID: sessionID), forSessionID: sessionID)
    }

    func interruptAudio(sessionID: UUID, reason: String) -> SessionEventDisposition {
        synchronizedState.handle(
            .audioInterrupted(sessionID: sessionID, reason: reason),
            forSessionID: sessionID)
    }

    func commitStableTranscript(
        sessionID: UUID,
        committedPrefix: String,
        tail: String
    ) -> SessionEventDisposition {
        synchronizedState.handle(
            .stableCommit(
                sessionID: sessionID,
                committedPrefix: committedPrefix,
                tail: tail),
            forSessionID: sessionID)
    }

    func recordPartialTranscript(sessionID: UUID, text: String) -> SessionEventDisposition {
        synchronizedState.handle(.partialSegment(sessionID: sessionID, text: text), forSessionID: sessionID)
    }

    func recordFinalTranscript(sessionID: UUID, text: String) -> SessionEventDisposition {
        synchronizedState.handle(.finalSegment(sessionID: sessionID, text: text), forSessionID: sessionID)
    }

    func acceptsStartTask(sessionID: UUID) -> Bool {
        synchronizedState.acceptsStartTask(sessionID: sessionID)
    }

    var hasAbortAdmission: Bool {
        synchronizedState.hasAbortAdmission
    }

    func reserveAbort(
        sessionID: UUID,
        condition: SessionAbortAdmissionCondition
    ) -> SessionAbortAdmissionToken? {
        synchronizedState.reserveAbort(sessionID: sessionID, condition: condition)
    }

    func abortAdmissionIsCurrent(_ token: SessionAbortAdmissionToken) -> Bool {
        synchronizedState.abortAdmissionIsCurrent(token)
    }

    func waitForAbortCompletion() async {
        await synchronizedState.waitForAbortCompletion()
    }

    @discardableResult
    func releaseAbortAdmission(_ token: SessionAbortAdmissionToken) -> Bool {
        synchronizedState.releaseAbortAdmission(token)
    }

    func snapshot() -> SessionSnapshot { synchronizedState.snapshot() }

    func toggleDecision() -> SessionToggleDecision {
        synchronizedState.toggleDecision()
    }

    func cancelDecision() -> SessionCancelDecision {
        synchronizedState.cancelDecision()
    }

    func finishBeforeTerminationDecision() -> SessionTerminationDecision {
        synchronizedState.finishBeforeTerminationDecision()
    }

    func saveBeforeTerminationDecision() -> SessionTerminationDecision {
        synchronizedState.saveBeforeTerminationDecision()
    }

    /// Atomically clears the current session state and matching attempt context. A stale session
    /// ID has no effect; any abort reservation remains owned until explicitly released.
    @discardableResult
    func reset(sessionID: UUID) -> Bool {
        synchronizedState.reset(sessionID: sessionID) { _ in
            guard context?.matches(sessionID: sessionID) == true else { return }
            context = nil
        }
    }

    var activeAttempt: EffectiveDictationAttempt? {
        synchronizedState.withCurrentSnapshot { snapshot in
            guard let context,
                  snapshot.sessionID == context.sessionID else { return nil }
            return context.attempt
        }
    }

    func context(for sessionID: UUID) -> ActiveDictationSessionContext? {
        synchronizedState.withCurrentSnapshot { snapshot in
            guard snapshot.sessionID == sessionID,
                  let context,
                  context.matches(sessionID: sessionID) else { return nil }
            return context
        }
    }

    func install(_ context: ActiveDictationSessionContext) {
        synchronizedState.withCurrentSnapshot { snapshot in
            guard snapshot.sessionID == context.sessionID else { return }
            self.context = context
        }
    }

}
