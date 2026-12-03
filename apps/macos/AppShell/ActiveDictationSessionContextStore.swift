import Foundation

/// Owns the synchronously readable context for the currently active dictation session.
/// Reads stay synchronous because speech callbacks must not hop through an actor or task.
final class ActiveDictationSessionContextStore: @unchecked Sendable {
    private let lock = NSLock()
    private var context: ActiveDictationSessionContext?

    var activeAttempt: EffectiveDictationAttempt? {
        lock.lock()
        defer { lock.unlock() }
        return context?.attempt
    }

    func context(for sessionID: UUID) -> ActiveDictationSessionContext? {
        lock.lock()
        defer { lock.unlock() }
        guard let context, context.matches(sessionID: sessionID) else { return nil }
        return context
    }

    func install(_ context: ActiveDictationSessionContext) {
        lock.lock()
        defer { lock.unlock() }
        self.context = context
    }

    @discardableResult
    func clear(sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard context?.matches(sessionID: sessionID) == true else { return false }
        context = nil
        return true
    }
}
