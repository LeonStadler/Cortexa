import Foundation

/// Prevents a new session from being admitted until cleanup has registered its journal finish.
final class SessionCleanupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cleanupSessionID: UUID?
    private var journalFinishRegistered = false

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cleanupSessionID != nil
    }

    func claim(sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard cleanupSessionID == nil else { return false }
        cleanupSessionID = sessionID
        journalFinishRegistered = false
        return true
    }

    func registerJournalFinish(sessionID: UUID, register: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard cleanupSessionID == sessionID,
              !journalFinishRegistered else { return false }
        register()
        journalFinishRegistered = true
        return true
    }

    func release(sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard cleanupSessionID == sessionID,
              journalFinishRegistered else { return false }
        cleanupSessionID = nil
        journalFinishRegistered = false
        return true
    }
}
