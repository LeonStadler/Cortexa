import Foundation

/// Describes the state-directed action for a user toggle without performing runtime effects.
public enum SessionToggleDecision: Equatable, Sendable {
    case cancelStart(sessionID: UUID)
    case stop(sessionID: UUID)
    case start
    case ignore
}

public enum SessionCancelDecision: Equatable, Sendable {
    case cancel(sessionID: UUID)
    case notRunning
    case missingSessionID
}

public enum SessionTerminationDecision: Equatable, Sendable {
    case stopActiveSession(sessionID: UUID)
    case cancelStartingSession(sessionID: UUID)
    case cancelActiveSession(sessionID: UUID)
    case waitForCleanup
}

public enum SessionCommandPolicy {
    /// Preserves the app's existing toggle behavior for the supplied session snapshot.
    public static func toggle(for snapshot: SessionSnapshot) -> SessionToggleDecision {
        if snapshot.state.isStarting {
            guard let sessionID = snapshot.sessionID else { return .ignore }
            return .cancelStart(sessionID: sessionID)
        }

        if snapshot.state.isRunning {
            guard let sessionID = snapshot.sessionID else { return .ignore }
            return .stop(sessionID: sessionID)
        }

        return .start
    }

    public static func cancel(for snapshot: SessionSnapshot) -> SessionCancelDecision {
        guard snapshot.state.isStarting || snapshot.state.isRunning else {
            return .notRunning
        }
        guard let sessionID = snapshot.sessionID else { return .missingSessionID }
        return .cancel(sessionID: sessionID)
    }

    public static func finishBeforeTermination(
        for snapshot: SessionSnapshot
    ) -> SessionTerminationDecision {
        if snapshot.state.isRunning, let sessionID = snapshot.sessionID {
            return .stopActiveSession(sessionID: sessionID)
        }
        if snapshot.state.isStarting, let sessionID = snapshot.sessionID {
            return .cancelStartingSession(sessionID: sessionID)
        }
        return .waitForCleanup
    }

    public static func saveBeforeTermination(
        for snapshot: SessionSnapshot
    ) -> SessionTerminationDecision {
        guard snapshot.state.isStarting || snapshot.state.isRunning,
              let sessionID = snapshot.sessionID else {
            return .waitForCleanup
        }
        return .cancelActiveSession(sessionID: sessionID)
    }
}
