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

    func begin(sessionID: UUID) throws {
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

/// Used only while the capture service's lifecycle lock is held.
struct CaptureActivationGeneration {
    private var current: UInt64 = 0

    mutating func next() -> UInt64 {
        current &+= 1
        return current
    }

    func acceptsStop(expected: UInt64?) -> Bool {
        guard let expected else { return true }
        return current == expected
    }
}

/// Cancellation observed after start returns triggers rollback before returning.
/// Cancellation after this function completes must be handled by the active session.
func performCaptureActivation(
    permit: AudioCaptureStartPermit?,
    sessionID: UUID?,
    start: () throws -> Void,
    rollback: () throws -> Void
) throws {
    if let permit {
        guard let sessionID else { throw AudioCaptureStartPermitError.wrongSession }
        try permit.begin(sessionID: sessionID)
    }
    try start()
    if permit?.isCancelled == true {
        try rollback()
        throw CancellationError()
    }
}
