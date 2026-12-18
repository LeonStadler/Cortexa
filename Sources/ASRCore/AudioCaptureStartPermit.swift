import Foundation

/// A single-use cancellation marker reserved for one capture attempt.
/// Cancelling it does not interrupt a blocking system call or imply cleanup.
/// The session owner must coordinate successful activation with cancellation and
/// stop the active capture if cancellation arrives after the final check.
public final class AudioCaptureStartPermit: @unchecked Sendable {
    public let sessionID: UUID
    private let lock = NSLock()
    private var cancelled = false
    private var used = false

    public init(sessionID: UUID) {
        self.sessionID = sessionID
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Atomically validates and consumes the permit. Capture adapters call this
    /// before touching hardware; a failed validation leaves hardware untouched.
    public func begin(sessionID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        guard self.sessionID == sessionID else { throw AudioCaptureStartPermitError.wrongSession }
        guard !used else { throw AudioCaptureStartPermitError.alreadyUsed }
        guard !cancelled else { throw CancellationError() }
        used = true
    }
}

public enum AudioCaptureStartPermitError: Error, Equatable, LocalizedError {
    case wrongSession
    case alreadyUsed
    case activationNotOwned

    public var errorDescription: String? {
        switch self {
        case .wrongSession: "Der Aufnahmestart gehört zu einer anderen Sitzung."
        case .alreadyUsed: "Die Freigabe für diesen Aufnahmestart wurde bereits verwendet."
        case .activationNotOwned: "Der abzubrechende Aufnahmestart konnte keiner aktiven Aufnahme zugeordnet werden."
        }
    }
}

