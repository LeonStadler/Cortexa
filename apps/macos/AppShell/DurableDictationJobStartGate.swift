import Foundation

/// Keeps cancellation ordered with the synchronous SQLite and journal setup for a new job.
/// The gate is claimed under the session lock, but storage work runs without that lock.
final class DurableDictationJobStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var activeSessionID: UUID?
    private var waiters: [UUID: [CheckedContinuation<Bool, Never>]] = [:]

    func begin(sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeSessionID == nil else { return false }
        activeSessionID = sessionID
        return true
    }

    func finish(sessionID: UUID) {
        lock.lock()
        guard activeSessionID == sessionID else {
            lock.unlock()
            return
        }
        activeSessionID = nil
        let sessionWaiters = waiters.removeValue(forKey: sessionID) ?? []
        lock.unlock()

        sessionWaiters.forEach { $0.resume(returning: true) }
    }

    /// Returns true only when this call waited for the matching durable job creation to finish.
    func waitForCompletion(sessionID: UUID) async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard activeSessionID == sessionID else {
                lock.unlock()
                continuation.resume(returning: false)
                return
            }
            waiters[sessionID, default: []].append(continuation)
            lock.unlock()
        }
    }
}
