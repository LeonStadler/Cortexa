import ASRCore
import Foundation

/// Binds asynchronous recognizer callbacks to the session and engine that created them.
final class ASRCallbackBinding: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var sessionID: UUID?
    private var engine: SpeechRecognitionEngine?

    func bind(engine: SpeechRecognitionEngine, sessionID: UUID?) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        self.sessionID = sessionID
        self.engine = engine
        return generation
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        sessionID = nil
        engine = nil
    }

    func accepts(
        generation candidateGeneration: UInt64,
        sessionID candidateSessionID: UUID?,
        engine candidateEngine: SpeechRecognitionEngine
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == candidateGeneration
            && sessionID == candidateSessionID
            && engine === candidateEngine
    }
}
