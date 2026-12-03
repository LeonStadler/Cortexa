import Foundation

struct DictationDurableJobStartOperations: Sendable {
    /// Validates and claims the coordinator's gate in one critical section owned by the session state.
    let admitAndClaimStart: @Sendable (
        UUID,
        DictationMode,
        @escaping @Sendable () -> Bool
    ) -> Bool
}

/// Keeps durable job admission and its matching in-flight wait on one owner.
/// Storage setup is deliberately executed after the caller releases the session lock.
final class DictationDurableJobStartCoordinator: @unchecked Sendable {
    private let operations: DictationDurableJobStartOperations
    private let startGate = DurableDictationJobStartGate()

    init(operations: DictationDurableJobStartOperations) {
        self.operations = operations
    }

    func begin(
        sessionID: UUID,
        runtimeMode: DictationMode,
        beginStorage: () throws -> Void
    ) throws {
        guard operations.admitAndClaimStart(
            sessionID,
            runtimeMode,
            { [startGate] in startGate.begin(sessionID: sessionID) }) else {
            throw CancellationError()
        }

        defer { startGate.finish(sessionID: sessionID) }
        try beginStorage()
    }

    /// Returns true only when this call waited for the matching session's durable job setup.
    func waitForCompletion(sessionID: UUID) async -> Bool {
        await startGate.waitForCompletion(sessionID: sessionID)
    }
}
