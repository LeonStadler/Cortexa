import Foundation

/// Serializes operations for one engine instance. An engine push must eventually
/// return: a timeout cannot safely release resources while that push is active.
actor DictationSpeechEngineOperationGate {
    struct Token: Equatable, Sendable {
        fileprivate let sessionID: UUID
        fileprivate let generation: UInt64
    }

    enum GateError: Error, Equatable {
        case sessionActive
        case staleSession
        case pushAlreadyActive
    }

    private enum Phase {
        case active(Token)
        case closing(Token, Task<Void, Never>)
        case idle
    }

    private var phase: Phase = .idle
    private var generation: UInt64 = 0
    private var inFlight: Task<Void, Error>?
    private(set) var closingWaiterCount = 0

    func begin(sessionID: UUID) throws -> Token {
        guard case .idle = phase else { throw GateError.sessionActive }
        generation += 1
        let token = Token(sessionID: sessionID, generation: generation)
        phase = .active(token)
        return token
    }

    /// Returns only after the push finishes. One asynchronous consumer supplies
    /// backpressure; concurrent pushes are rejected rather than queued.
    func push(token: Token, operation: @escaping @Sendable () async throws -> Void) async throws {
        guard case let .active(current) = phase, current == token else { throw GateError.staleSession }
        guard inFlight == nil else { throw GateError.pushAlreadyActive }
        let task = Task.detached {
            try await operation()
        }
        inFlight = task
        let result = await task.result
        if case let .active(current) = phase, current == token { inFlight = nil }
        try result.get()
    }

    /// Invalidates admission immediately and waits for
    /// any running push before calling cancel/release exactly once. Concurrent
    /// callers for the same token share the same completion barrier.
    func invalidateAndCancel(token: Token, operation: @escaping @Sendable () async -> Void) async throws {
        let barrier: Task<Void, Never>
        switch phase {
        case let .active(current) where current == token:
            let previous = inFlight
            barrier = Task.detached {
                _ = await previous?.result
                await operation()
            }
            phase = .closing(token, barrier)
        case let .closing(current, existing) where current == token:
            barrier = existing
            closingWaiterCount += 1
        default:
            throw GateError.staleSession
        }
        await barrier.value
        if case let .closing(current, _) = phase, current == token {
            inFlight = nil
            closingWaiterCount = 0
            phase = .idle
        }
    }

    func isActive(_ token: Token) -> Bool {
        guard case let .active(current) = phase, current == token else { return false }
        return true
    }
}
