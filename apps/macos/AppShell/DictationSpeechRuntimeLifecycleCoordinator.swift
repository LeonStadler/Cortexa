import Foundation

enum DictationSpeechRuntimeUnloadAdmission: Sendable {
    case notPrepared
    case sessionActive
    case admitted
}

struct DictationSpeechRuntimeLifecycleOperations: Sendable {
    let retentionTimeoutIfPrepared: @Sendable () -> TimeInterval?
    let unloadAdmission: @Sendable () -> DictationSpeechRuntimeUnloadAdmission
    let unloadRuntime: @Sendable () throws -> Void
    let rebindCallbacks: @Sendable () -> Void
    let publishDiagnostic: @Sendable (String) -> Void
    let publishDebug: @Sendable (String) -> Void
}

final class DictationSpeechRuntimeLifecycleCoordinator: @unchecked Sendable {
    private let operations: DictationSpeechRuntimeLifecycleOperations
    private let retentionCoordinator: SpeechRuntimeRetentionCoordinator

    init(
        operations: DictationSpeechRuntimeLifecycleOperations,
        sleep: @escaping SpeechRuntimeRetentionCoordinator.Sleep
    ) {
        self.operations = operations
        retentionCoordinator = SpeechRuntimeRetentionCoordinator(sleep: sleep)
    }

    func scheduleUnloadIfNeeded() {
        guard let timeout = operations.retentionTimeoutIfPrepared() else {
            cancelPendingUnload()
            return
        }

        retentionCoordinator.schedule(
            after: timeout,
            attempt: { [weak self] in
                self?.unloadPreparedRuntimeIfIdle() ?? .notPrepared
            },
            onRetry: { [operations] message in
                operations.publishDiagnostic(message)
            },
            onScheduled: { [operations] timeout in
                operations.publishDebug("runtime.unload.scheduled after=\(Int(timeout))s")
            })
    }

    func cancelPendingUnload() {
        retentionCoordinator.cancel()
    }

    func cancelPendingUnloadAndWait() async {
        await retentionCoordinator.cancelAndWait()
    }

    private func unloadPreparedRuntimeIfIdle() -> SpeechRuntimeRetentionOutcome {
        switch operations.unloadAdmission() {
        case .notPrepared:
            return .notPrepared
        case .sessionActive:
            return .deferUntilIdle
        case .admitted:
            break
        }

        do {
            try operations.unloadRuntime()
        } catch {
            return .retry("ASR-Modell konnte nicht freigegeben werden: \(error.localizedDescription)")
        }

        operations.rebindCallbacks()
        operations.publishDiagnostic(
            "ASR runtime war im Leerlauf zu lange inaktiv und wird beim nächsten Start neu geladen."
        )
        operations.publishDebug("runtime.unload.completed")
        return .unloaded
    }
}
