import AIProcessingCore
import Foundation

/// Keeps provider configuration changes from mutating the service used by an active dictation.
final class AIProcessingServiceSessionStore: @unchecked Sendable {
    private struct ActiveSession {
        let id: UUID
        let service: AIProcessingService
    }

    private let lock = NSLock()
    private var configuredService: AIProcessingService
    private var activeSession: ActiveSession?

    init(initialService: AIProcessingService) {
        configuredService = initialService
    }

    func updateConfiguredService(_ service: AIProcessingService) {
        lock.lock()
        defer { lock.unlock() }
        configuredService = service
    }

    func configured() -> AIProcessingService {
        lock.lock()
        defer { lock.unlock() }
        return configuredService
    }

    func beginSession(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeSession == nil else { return false }
        activeSession = ActiveSession(id: id, service: configuredService)
        return true
    }

    func service(forSessionID id: UUID) -> AIProcessingService? {
        lock.lock()
        defer { lock.unlock() }
        guard activeSession?.id == id else { return nil }
        return activeSession?.service
    }

    @discardableResult
    func endSession(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeSession?.id == id else { return false }
        activeSession = nil
        return true
    }
}
