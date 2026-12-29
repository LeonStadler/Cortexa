import ASRCore
import Foundation

/// A reservation covers preparation, capture activation, and any cleanup after invalidation.
/// Admit the reservation atomically with the session, before any asynchronous work;
/// invalidating an unknown session cannot prevent a later reservation.
/// The caller must finish only after an invalidated successful start has been stopped and drained.
final class DictationCaptureStartGate: @unchecked Sendable {
    struct Token: Hashable, Sendable {
        let sessionID: UUID
        fileprivate let generation: UUID
    }

    enum ActivationDisposition: Equatable, Sendable {
        case accepted
        case cleanupRequired
        case stale
    }

    private struct Reservation {
        let token: Token
        let permit: AudioCaptureStartPermit
        var invalidated: Bool
        var activationAttempted: Bool
        var activationInFlight: Bool
        var waiters: [CheckedContinuation<Void, Never>]
    }

    private let lock = NSLock()
    private var reservation: Reservation?
    private var invalidatedSessionID: UUID?

    var pendingWaiterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reservation?.waiters.count ?? 0
    }

    func begin(sessionID: UUID) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        guard reservation == nil, invalidatedSessionID != sessionID else { return nil }
        invalidatedSessionID = nil
        let token = Token(sessionID: sessionID, generation: UUID())
        reservation = Reservation(
            token: token, permit: AudioCaptureStartPermit(sessionID: sessionID),
            invalidated: false, activationAttempted: false, activationInFlight: false, waiters: [])
        return token
    }

    /// Returns only the permit belonging to the currently reserved session.
    func permit(sessionID: UUID) -> AudioCaptureStartPermit? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = reservation, current.token.sessionID == sessionID,
              !current.invalidated else { return nil }
        return current.permit
    }

    func token(sessionID: UUID) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = reservation, current.token.sessionID == sessionID else { return nil }
        return current.token
    }

    /// Called only when the owning start task has returned from capture and cleanup.
    func finishStartTask(sessionID: UUID) {
        lock.lock()
        guard let current = reservation, current.token.sessionID == sessionID,
              !current.activationInFlight else {
            lock.unlock()
            return
        }
        current.permit.cancel()
        invalidatedSessionID = sessionID
        reservation = nil
        lock.unlock()
        current.waiters.forEach { $0.resume() }
    }

    /// Marks the point before the adapter is invoked. The adapter must independently
    /// honor session cancellation if it arrives before its own start call begins.
    func beginActivation(_ token: Token) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var current = reservation, current.token == token,
              !current.invalidated, !current.activationAttempted else { return false }
        current.activationAttempted = true
        current.activationInFlight = true
        reservation = current
        return true
    }

    func isValid(_ token: Token) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let reservation, reservation.token == token else { return false }
        return !reservation.invalidated
    }

    /// Invalidates synchronously; callers may then wait without holding any lock.
    func invalidate(sessionID: UUID) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        guard var current = reservation, current.token.sessionID == sessionID else { return nil }
        current.invalidated = true
        current.permit.cancel()
        invalidatedSessionID = sessionID
        reservation = current
        return current.token
    }

    /// A cancelled task that never entered capture can release immediately.
    func finishIfNeverActivated(_ token: Token) -> Bool {
        lock.lock()
        guard let current = reservation, current.token == token, current.invalidated,
              !current.activationAttempted else {
            lock.unlock()
            return false
        }
        reservation = nil
        lock.unlock()
        current.waiters.forEach { $0.resume() }
        return true
    }

    /// Atomically checks invalidation after activation returns. When invalidated, the
    /// reservation stays held until the caller stops/drains capture and calls finishCleanup.
    func completeActivation(_ token: Token) -> ActivationDisposition {
        lock.lock()
        guard let current = reservation, current.token == token,
              current.activationAttempted, !current.activationInFlight else {
            lock.unlock()
            return .stale
        }
        guard !current.invalidated else {
            lock.unlock()
            return .cleanupRequired
        }
        reservation = nil
        lock.unlock()
        current.waiters.forEach { $0.resume() }
        return .accepted
    }

    /// Call only after a failed start or invalidated successful start has been cleaned up.
    @discardableResult
    func finishCleanup(_ token: Token) -> Bool {
        lock.lock()
        guard let current = reservation, current.token == token, !current.activationInFlight else {
            lock.unlock()
            return false
        }
        reservation = nil
        lock.unlock()
        current.waiters.forEach { $0.resume() }
        return true
    }

    /// Records that the synchronous adapter start has returned, successfully or not.
    func activationReturned(_ token: Token) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var current = reservation, current.token == token, current.activationInFlight else { return false }
        current.activationInFlight = false
        reservation = current
        return true
    }

    func waitForCompletion(_ token: Token) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard var current = reservation, current.token == token else {
                lock.unlock()
                continuation.resume()
                return
            }
            current.waiters.append(continuation)
            reservation = current
            lock.unlock()
        }
    }
}
