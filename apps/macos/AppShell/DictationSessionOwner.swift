import Foundation
import SessionCore

/// Owns the synchronously readable lifecycle state and execution context for dictation.
///
/// Audio and ASR callbacks need synchronous, ordered access. The lifecycle machine,
/// abort reservation, and session-bound execution context therefore share one short lock.
/// Callers must release this lock before invoking runtime callbacks or performing I/O.
/// When the runtime session lock is also needed, acquire it first, then this owner lock.
final class DictationSessionOwner: @unchecked Sendable {
    private let lock = NSLock()
    private var machine = TranscriptionSessionStateMachine()
    private var abortAdmission: SessionAbortAdmissionToken?
    private var context: ActiveDictationSessionContext?

    func handle(_ event: SessionEvent) -> SessionEventDisposition {
        locked { machine.handle(event) }
    }

    func handle(_ event: SessionEvent, forSessionID sessionID: UUID) -> SessionEventDisposition {
        locked {
            guard machine.snapshot().sessionID == sessionID else { return .ignoredStaleSession }
            return machine.handle(event)
        }
    }

    func acceptsStartTask(sessionID: UUID) -> Bool {
        locked { machine.snapshot().acceptsStartTask(sessionID: sessionID) }
    }

    var hasAbortAdmission: Bool {
        locked { abortAdmission != nil }
    }

    func reserveAbort(
        sessionID: UUID,
        condition: SessionAbortAdmissionCondition
    ) -> SessionAbortAdmissionToken? {
        locked {
            let snapshot = machine.snapshot()
            guard snapshot.sessionID == sessionID, abortAdmission == nil else { return nil }
            switch condition {
            case .currentSession:
                break
            case .abortableSession:
                guard snapshot.state.isAbortable else { return nil }
            }
            let token = SessionAbortAdmissionToken(sessionID: sessionID)
            abortAdmission = token
            return token
        }
    }

    func abortAdmissionIsCurrent(_ token: SessionAbortAdmissionToken) -> Bool {
        locked {
            let snapshot = machine.snapshot()
            return abortAdmission == token
                && snapshot.sessionID == token.sessionID
                && snapshot.state.isAbortable
        }
    }

    @discardableResult
    func releaseAbortAdmission(_ token: SessionAbortAdmissionToken) -> Bool {
        locked {
            guard abortAdmission == token else { return false }
            abortAdmission = nil
            return true
        }
    }

    func snapshot() -> SessionSnapshot { locked { machine.snapshot() } }

    func toggleDecision() -> SessionToggleDecision {
        locked { SessionCommandPolicy.toggle(for: machine.snapshot()) }
    }

    func cancelDecision() -> SessionCancelDecision {
        locked { SessionCommandPolicy.cancel(for: machine.snapshot()) }
    }

    func finishBeforeTerminationDecision() -> SessionTerminationDecision {
        locked { SessionCommandPolicy.finishBeforeTermination(for: machine.snapshot()) }
    }

    func saveBeforeTerminationDecision() -> SessionTerminationDecision {
        locked { SessionCommandPolicy.saveBeforeTermination(for: machine.snapshot()) }
    }

    /// Reset deliberately leaves abort admission reserved until the lifecycle owner releases it.
    func reset() { locked { machine.reset() } }

    var activeAttempt: EffectiveDictationAttempt? {
        locked {
            guard let context,
                  machine.snapshot().sessionID == context.sessionID else { return nil }
            return context.attempt
        }
    }

    func context(for sessionID: UUID) -> ActiveDictationSessionContext? {
        locked {
            guard machine.snapshot().sessionID == sessionID,
                  let context,
                  context.matches(sessionID: sessionID) else { return nil }
            return context
        }
    }

    func install(_ context: ActiveDictationSessionContext) {
        locked {
            guard machine.snapshot().sessionID == context.sessionID else { return }
            self.context = context
        }
    }

    @discardableResult
    func clear(sessionID: UUID) -> Bool {
        locked {
            guard context?.matches(sessionID: sessionID) == true else { return false }
            context = nil
            return true
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
