import ASRCore
import Foundation

struct CaptureActivationID: Equatable, Sendable {
    let generation: UInt64
}

/// Used only while the capture service's lifecycle lock is held.
struct CaptureActivationGeneration {
    private var current: UInt64 = 0

    mutating func next() -> CaptureActivationID {
        current &+= 1
        return CaptureActivationID(generation: current)
    }

    func acceptsStop(expected: CaptureActivationID?) -> Bool {
        guard let expected else { return true }
        return current == expected.generation
    }
}

/// Cancellation observed after start returns triggers rollback before returning.
/// Cancellation after this function completes must be handled by the active session.
@discardableResult
func performCaptureActivation(
    permit: AudioCaptureStartPermit?,
    sessionID: UUID?,
    start: () throws -> CaptureActivationID,
    rollback: (CaptureActivationID) throws -> Void
) throws -> CaptureActivationID {
    if let permit {
        guard let sessionID else { throw AudioCaptureStartPermitError.wrongSession }
        try permit.begin(sessionID: sessionID)
    }
    let activation = try start()
    if permit?.isCancelled == true {
        try rollback(activation)
        throw CancellationError()
    }
    return activation
}
