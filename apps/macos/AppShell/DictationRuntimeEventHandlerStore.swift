import Foundation

/// Synchronizes callback registration with runtime event delivery.
final class DictationRuntimeEventHandlerStore: @unchecked Sendable {
    typealias StatusHandler = (DictationRuntimeStatus) -> Void
    typealias StringHandler = (String) -> Void
    typealias FinalTranscriptHandler = (FinalTranscriptEvent) -> Void
    typealias SessionActivityHandler = (Bool) -> Void
    typealias PermissionInteractionHandler = () -> Void

    private struct Handlers {
        var status: StatusHandler?
        var diagnostic: StringHandler?
        var debugEvent: StringHandler?
        var transcript: StringHandler?
        var finalTranscript: FinalTranscriptHandler?
        var sessionActivityChanged: SessionActivityHandler?
        var permissionInteractionFinished: PermissionInteractionHandler?
    }

    private let lock = NSLock()
    private var handlers = Handlers()

    var onStatus: StatusHandler? {
        get { read { $0.status } }
        set { update { $0.status = newValue } }
    }

    var onDiagnostic: StringHandler? {
        get { read { $0.diagnostic } }
        set { update { $0.diagnostic = newValue } }
    }

    var onDebugEvent: StringHandler? {
        get { read { $0.debugEvent } }
        set { update { $0.debugEvent = newValue } }
    }

    var onTranscript: StringHandler? {
        get { read { $0.transcript } }
        set { update { $0.transcript = newValue } }
    }

    var onFinalTranscript: FinalTranscriptHandler? {
        get { read { $0.finalTranscript } }
        set { update { $0.finalTranscript = newValue } }
    }

    var onSessionActivityChanged: SessionActivityHandler? {
        get { read { $0.sessionActivityChanged } }
        set { update { $0.sessionActivityChanged = newValue } }
    }

    var onPermissionInteractionFinished: PermissionInteractionHandler? {
        get { read { $0.permissionInteractionFinished } }
        set { update { $0.permissionInteractionFinished = newValue } }
    }

    func publishStatus(_ value: DictationRuntimeStatus) {
        onStatus?(value)
    }

    func publishDiagnostic(_ value: String) {
        onDiagnostic?(value)
    }

    func publishDebugEvent(_ value: String) {
        onDebugEvent?(value)
    }

    func publishTranscript(_ value: String) {
        onTranscript?(value)
    }

    func publishFinalTranscript(_ value: FinalTranscriptEvent) {
        onFinalTranscript?(value)
    }

    func publishSessionActivityChanged(_ value: Bool) {
        onSessionActivityChanged?(value)
    }

    func publishPermissionInteractionFinished() {
        onPermissionInteractionFinished?()
    }

    private func read<Value>(_ value: (Handlers) -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value(handlers)
    }

    private func update(_ change: (inout Handlers) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&handlers)
    }
}
