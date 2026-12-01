import Foundation

/// Owns the generation contract for status updates projected to the AppShell.
///
/// Runtime callbacks may complete after a newer session has started. A generation token lets the
/// presentation boundary reject those stale updates without coupling status projection to the
/// session state lock.
final class DictationSessionStatusCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var latestSessionID: UUID?
    private var generation: UInt64 = 0
    private var terminalSessionID: UUID?

    func begin(sessionID: UUID) {
        locked {
            latestSessionID = sessionID
            generation &+= 1
            terminalSessionID = nil
        }
    }

    func currentGeneration() -> UInt64 {
        locked { generation }
    }

    func isCurrent(generation candidate: UInt64) -> Bool {
        locked { generation == candidate }
    }

    func markTerminal(sessionID: UUID) {
        locked {
            guard terminalSessionID != sessionID else { return }
            generation &+= 1
            terminalSessionID = sessionID
        }
    }

    func recordStatus(_ value: String, sessionID: UUID) -> UInt64? {
        locked {
            guard latestSessionID == sessionID else { return nil }
            let isTerminal = value == "Idle" || value == "Error"
            guard isTerminal || terminalSessionID != sessionID else { return nil }
            if isTerminal { terminalSessionID = sessionID }
            generation &+= 1
            return generation
        }
    }

    func isCurrent(sessionID: UUID, generation candidate: UInt64) -> Bool {
        locked {
            latestSessionID == sessionID && generation == candidate
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
