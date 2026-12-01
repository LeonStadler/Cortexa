import Foundation

/// Serializes access to the pure session state machine for synchronous system callbacks.
///
/// Audio and hotkey entry points currently need synchronous event ordering. This owner keeps
/// that boundary small while leaving transition rules in `TranscriptionSessionStateMachine`.
public final class SynchronizedSessionState: @unchecked Sendable {
    private let lock = NSLock()
    private var machine = TranscriptionSessionStateMachine()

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

    public func snapshot() -> SessionSnapshot {
        locked { machine.snapshot() }
    }

    public func reset() {
        locked { machine.reset() }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
