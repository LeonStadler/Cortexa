import Foundation

/// Describes the state-directed action for a user toggle without performing runtime effects.
public enum SessionToggleDecision: Equatable, Sendable {
    case cancelStart(sessionID: UUID)
    case stop(sessionID: UUID)
    case start
    case ignore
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
}
