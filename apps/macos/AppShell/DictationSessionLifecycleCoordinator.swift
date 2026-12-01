import Foundation

struct DictationSessionLifecycleOperations: Sendable {
    let cleanupIsActive: @Sendable () -> Bool
    let waitForCleanup: @Sendable () async -> Void
    let admitCancellation: @Sendable (UUID) -> Bool
    let invalidateLiveInsertion: @Sendable () -> Void
    let waitForInsertion: @Sendable () async -> Void
    let cancelSpeech: @Sendable () -> Void
    let markInterrupted: @Sendable (UUID) throws -> Void
    let stopAudioAndDrain: @Sendable () async throws -> Void
    let flushAudioJournal: @Sendable () throws -> Void
    let cleanupSession: @Sendable (UUID) async -> Bool
    let finishJournal: @Sendable (UUID) -> Void
    let publishDiagnostic: @Sendable (String) -> Void
}

/// Owns the asynchronous cancellation sequence while the synchronous state owner admits events.
actor DictationSessionLifecycleCoordinator {
    private let startTasks: DictationStartTaskCoordinator
    private let operations: DictationSessionLifecycleOperations

    init(
        startTasks: DictationStartTaskCoordinator,
        operations: DictationSessionLifecycleOperations
    ) {
        self.startTasks = startTasks
        self.operations = operations
    }

    func cancel(sessionID: UUID) async -> Bool {
        if operations.cleanupIsActive() {
            await operations.waitForCleanup()
        }

        guard operations.admitCancellation(sessionID) else {
            if operations.cleanupIsActive() {
                await operations.waitForCleanup()
            }
            return false
        }

        operations.invalidateLiveInsertion()
        await operations.waitForInsertion()
        let hadStartTask = await startTasks.cancelTask(for: sessionID)
        operations.cancelSpeech()

        do {
            try operations.markInterrupted(sessionID)
        } catch is CancellationError {
            // A newer session owns the durable job.
        } catch {
            operations.publishDiagnostic(
                "Diktatstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }

        do {
            try await operations.stopAudioAndDrain()
        } catch {
            operations.publishDiagnostic(
                "Audioaufnahme konnte nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
        }

        do {
            try operations.flushAudioJournal()
        } catch {
            operations.publishDiagnostic(
                "Gesichertes Audio konnte nicht vollständig geschrieben werden: \(error.localizedDescription)")
        }

        if await operations.cleanupSession(sessionID), !hadStartTask {
            operations.finishJournal(sessionID)
        }
        return true
    }
}
