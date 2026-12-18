import ASRCore
import Foundation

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
