import Foundation

/// Delivers runtime events to the AppShell and rejects stale session status before publication.
final class DictationRuntimeEventPublisher: @unchecked Sendable {
    private let handlerStore = DictationRuntimeEventHandlerStore()
    private let sessionStatusCoordinator = DictationSessionStatusCoordinator()

    var onStatus: ((DictationRuntimeStatus) -> Void)? {
        get { handlerStore.onStatus }
        set { handlerStore.onStatus = newValue }
    }

    var onDiagnostic: ((String) -> Void)? {
        get { handlerStore.onDiagnostic }
        set { handlerStore.onDiagnostic = newValue }
    }

    var onDebugEvent: ((String) -> Void)? {
        get { handlerStore.onDebugEvent }
        set { handlerStore.onDebugEvent = newValue }
    }

    var onTranscript: ((String) -> Void)? {
        get { handlerStore.onTranscript }
        set { handlerStore.onTranscript = newValue }
    }

    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)? {
        get { handlerStore.onFinalTranscript }
        set { handlerStore.onFinalTranscript = newValue }
    }

    var onSessionActivityChanged: ((Bool) -> Void)? {
        get { handlerStore.onSessionActivityChanged }
        set { handlerStore.onSessionActivityChanged = newValue }
    }

    var onPermissionInteractionFinished: (() -> Void)? {
        get { handlerStore.onPermissionInteractionFinished }
        set { handlerStore.onPermissionInteractionFinished = newValue }
    }

    func beginSession(sessionID: UUID) {
        sessionStatusCoordinator.begin(sessionID: sessionID)
    }

    func currentStatusGeneration() -> UInt64 {
        sessionStatusCoordinator.currentGeneration()
    }

    func markSessionTerminal(sessionID: UUID) {
        sessionStatusCoordinator.markTerminal(sessionID: sessionID)
    }

    func publishStatus(
        _ value: DictationRuntimeStatus,
        ifSessionStatusGenerationIs generation: UInt64
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.sessionStatusCoordinator.isCurrent(generation: generation) else { return }
            self.handlerStore.publishStatus(value)
        }
    }

    func publishStatus(_ value: DictationRuntimeStatus, forSessionID sessionID: UUID) {
        let generation = sessionStatusCoordinator.recordStatus(value, sessionID: sessionID)
        guard let generation else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.sessionStatusCoordinator.isCurrent(
                      sessionID: sessionID,
                      generation: generation) else { return }
            self.handlerStore.publishStatus(value)
        }
    }

    func publishDiagnostic(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.handlerStore.publishDiagnostic(value)
        }
    }

    func publishDebugEvent(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.handlerStore.publishDebugEvent(value)
        }
    }

    func publishTranscript(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            self?.handlerStore.publishTranscript(value)
        }
    }

    func publishFinalTranscript(_ value: FinalTranscriptEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.handlerStore.publishFinalTranscript(value)
        }
    }

    func publishSessionActivityChanged(_ isActive: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.handlerStore.publishSessionActivityChanged(isActive)
        }
    }

    func publishPermissionInteractionFinished() {
        DispatchQueue.main.async { [weak self] in
            self?.handlerStore.publishPermissionInteractionFinished()
        }
    }
}
