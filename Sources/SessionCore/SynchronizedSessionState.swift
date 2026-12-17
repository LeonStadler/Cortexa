import Foundation

/// Serializes access to the pure session state machine for synchronous system callbacks.
///
/// Audio and hotkey entry points currently need synchronous event ordering. This owner keeps
/// that boundary small while leaving transition rules in `TranscriptionSessionStateMachine`.
public final class SynchronizedSessionState: @unchecked Sendable {
    private let lock = NSLock()
    private var machine = TranscriptionSessionStateMachine()
    private var abortAdmission: SessionAbortAdmissionToken?
    private var abortWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopFailureRecoverySessionID: UUID?

    public init() {}

    @discardableResult
    public func handle(_ event: SessionEvent) -> SessionEventDisposition {
        locked { machine.handle(event) }
    }

    /// Validates session ownership and applies the event as one serialized operation.
    @discardableResult
    public func handle(
        _ event: SessionEvent,
        forSessionID sessionID: UUID
    ) -> SessionEventDisposition {
        locked {
            guard machine.snapshot().sessionID == sessionID else {
                return .ignoredStaleSession
            }
            return machine.handle(event)
        }
    }

    public func acceptsStartTask(sessionID: UUID) -> Bool {
        locked { machine.snapshot().acceptsStartTask(sessionID: sessionID) }
    }

    /// Stop wins atomically only when no earlier abort has reserved this session.
    @discardableResult
    public func requestStop(sessionID: UUID) -> SessionEventDisposition {
        locked {
            guard machine.snapshot().sessionID == sessionID else {
                return .ignoredStaleSession
            }
            guard abortAdmission == nil else {
                return .ignoredInvalidTransition
            }
            return machine.handle(.stopRequested(sessionID: sessionID))
        }
    }

    /// Atomically changes an admitted stop from finalizing to recoverable failure and keeps
    /// external abort callbacks from taking ownership while stop decides whether stable text
    /// can be recovered. The marker is cleared by a session-bound reset or transferred to the
    /// stop-owned abort admission.
    @discardableResult
    public func beginStopFailureRecovery(sessionID: UUID, reason: String) -> SessionEventDisposition {
        locked {
            let snapshot = machine.snapshot()
            guard snapshot.sessionID == sessionID else { return .ignoredStaleSession }
            guard abortAdmission == nil,
                  stopFailureRecoverySessionID == nil,
                  snapshot.state == .finalizing else { return .ignoredInvalidTransition }
            let disposition = machine.handle(.sessionFailed(sessionID: sessionID, reason: reason))
            if disposition == .applied {
                stopFailureRecoverySessionID = sessionID
            }
            return disposition
        }
    }

    public var hasAbortAdmission: Bool {
        locked { abortAdmission != nil }
    }

    public func reserveAbort(
        sessionID: UUID,
        condition: SessionAbortAdmissionCondition
    ) -> SessionAbortAdmissionToken? {
        locked {
            let snapshot = machine.snapshot()
            guard snapshot.sessionID == sessionID,
                  abortAdmission == nil else {
                return nil
            }
            switch condition {
            case .currentSession:
                if stopFailureRecoverySessionID == sessionID {
                    stopFailureRecoverySessionID = nil
                }
            case .abortableSession:
                guard snapshot.state.isAbortable,
                      !snapshot.state.allowsFinalizationWork,
                      stopFailureRecoverySessionID != sessionID else { return nil }
            }
            let token = SessionAbortAdmissionToken(sessionID: sessionID)
            abortAdmission = token
            return token
        }
    }

    public func abortAdmissionIsCurrent(_ token: SessionAbortAdmissionToken) -> Bool {
        locked {
            let snapshot = machine.snapshot()
            return abortAdmission == token
                && snapshot.sessionID == token.sessionID
                && snapshot.state.isAbortable
        }
    }

    @discardableResult
    public func releaseAbortAdmission(_ token: SessionAbortAdmissionToken) -> Bool {
        let waiters: [CheckedContinuation<Void, Never>]? = locked {
            guard abortAdmission == token else { return nil }
            abortAdmission = nil
            let pending = abortWaiters
            abortWaiters.removeAll()
            return pending
        }
        guard let waiters else { return false }
        waiters.forEach { $0.resume() }
        return true
    }

    public func waitForAbortCompletion() async {
        await withCheckedContinuation { continuation in
            let shouldWait = locked {
                guard abortAdmission != nil else { return false }
                abortWaiters.append(continuation)
                return true
            }
            if !shouldWait { continuation.resume() }
        }
    }

    public func snapshot() -> SessionSnapshot {
        locked { machine.snapshot() }
    }

    /// Runs a short, synchronous projection while the session state remains serialized.
    /// The closure must not call back into this owner, wait, or perform I/O.
    public func withCurrentSnapshot<Result>(_ projection: (SessionSnapshot) -> Result) -> Result {
        locked { projection(machine.snapshot()) }
    }

    /// Calculates a toggle decision from the same serialized state used for transitions.
    public func toggleDecision() -> SessionToggleDecision {
        locked { SessionCommandPolicy.toggle(for: machine.snapshot()) }
    }

    /// Calculates a cancellation decision from the current serialized session state.
    public func cancelDecision() -> SessionCancelDecision {
        locked { SessionCommandPolicy.cancel(for: machine.snapshot()) }
    }

    /// Calculates the finish-before-termination action from the current state.
    public func finishBeforeTerminationDecision() -> SessionTerminationDecision {
        locked { SessionCommandPolicy.finishBeforeTermination(for: machine.snapshot()) }
    }

    /// Calculates the save-before-termination action from the current state.
    public func saveBeforeTerminationDecision() -> SessionTerminationDecision {
        locked { SessionCommandPolicy.saveBeforeTermination(for: machine.snapshot()) }
    }

    public func reset() {
        // The lifecycle owner releases an abort reservation after cleanup and journal finish.
        locked {
            machine.reset()
            stopFailureRecoverySessionID = nil
        }
    }

    /// Resets only the matching active session. `resetContext` runs under the same lock, after
    /// ownership is verified and before the state machine is cleared, so session-bound context
    /// can be removed atomically with state. The closure must not call this owner, wait, or do I/O.
    @discardableResult
    public func reset(
        sessionID: UUID,
        resetContext: (SessionSnapshot) -> Void
    ) -> Bool {
        locked {
            let snapshot = machine.snapshot()
            guard snapshot.sessionID == sessionID else { return false }
            resetContext(snapshot)
            machine.reset()
            stopFailureRecoverySessionID = nil
            return true
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

public enum SessionAbortAdmissionCondition: Sendable {
    /// An exact current-session abort, including cleanup owned by a failed stop.
    case currentSession
    /// An external abort that may win only before stop has entered finalization.
    case abortableSession
}

public struct SessionAbortAdmissionToken: Equatable, Sendable {
    public let sessionID: UUID
    private let reservationID: UUID

    public init(sessionID: UUID) {
        self.sessionID = sessionID
        self.reservationID = UUID()
    }
}
