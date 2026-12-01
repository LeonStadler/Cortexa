import Foundation

/// Prevents a new session from being admitted until cleanup has registered its journal finish.
final class SessionCleanupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cleanupSessionID: UUID?
    private var journalFinishRegistered = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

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
        guard cleanupSessionID == sessionID,
              journalFinishRegistered else {
            lock.unlock()
            return false
        }
        cleanupSessionID = nil
        journalFinishRegistered = false
        let waiters = releaseWaiters
        releaseWaiters.removeAll(keepingCapacity: true)
        lock.unlock()
        waiters.forEach { $0.resume() }
        return true
    }

    func waitUntilInactive() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard cleanupSessionID != nil else {
                lock.unlock()
                continuation.resume()
                return
            }
            releaseWaiters.append(continuation)
            lock.unlock()
        }
    }
}
