import Foundation

struct DictationStartRequestOperations: Sendable {
    let cancelPendingUnloadAndWait: @Sendable () async -> Void
    let admit: @Sendable (DictationStartOptions) -> DictationSessionStartAdmission
    let publishDiagnostic: @Sendable (String) -> Void
    let invalidateASRCallbacks: @Sendable () -> Void
    let registerStartTask: @Sendable (UUID, DictationStartOptions, Task<Void, Error>?) async -> Void
    let cancelReprocessingTask: @Sendable (Task<Void, Error>?) -> Void
}

/// Owns the ordered effects for a requested dictation start.
struct DictationStartRequestCoordinator: Sendable {
    private let operations: DictationStartRequestOperations

    init(operations: DictationStartRequestOperations) {
        self.operations = operations
    }

    func start(options: DictationStartOptions) async {
        await operations.cancelPendingUnloadAndWait()
        let admission = operations.admit(options)

        guard case let .accepted(sessionID, reprocessingTask) = admission else {
            guard case let .rejected(message) = admission else { return }
            operations.publishDiagnostic(message)
            return
        }

        operations.invalidateASRCallbacks()
        await operations.registerStartTask(sessionID, options, reprocessingTask)
        operations.cancelReprocessingTask(reprocessingTask)
    }
}
