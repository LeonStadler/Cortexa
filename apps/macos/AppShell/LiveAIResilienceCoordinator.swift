import AIProcessingCore
import Foundation

/// Owns cooldown and repeated-failure diagnostic policy for live AI processing.
final class LiveAIResilienceCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var cooldownUntil: Date?
    private var lastFailureDiagnostic: (message: String, date: Date)?

    func shouldAttemptLiveProcessing(at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let cooldownUntil else { return true }
        return cooldownUntil <= now
    }

    func recordLiveOutcome(_ outcome: AIProcessingOutcome, at now: Date) {
        guard case .failedFallback(_, _, let reason) = outcome,
              isTransientFailure(reason) else { return }
        lock.lock()
        defer { lock.unlock() }
        cooldownUntil = now.addingTimeInterval(8)
    }

    func shouldEmitLiveFailureDiagnostic(message: String, at now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let lastFailureDiagnostic,
           now.timeIntervalSince(lastFailureDiagnostic.date) < 12,
           lastFailureDiagnostic.message == message {
            return false
        }
        lastFailureDiagnostic = (message, now)
        return true
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        cooldownUntil = nil
        lastFailureDiagnostic = nil
    }

    private func isTransientFailure(_ reason: String) -> Bool {
        let lowered = reason.lowercased()
        return lowered.contains("verbindung zum server konnte nicht hergestellt werden")
            || lowered.contains("connection")
            || lowered.contains("timed out")
            || lowered.contains("timeout")
            || lowered.contains("network")
    }
}
