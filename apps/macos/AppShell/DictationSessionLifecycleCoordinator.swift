import Foundation
import SessionCore

struct DictationSessionLifecycleOperations: Sendable {
    let cleanupIsActive: @Sendable () -> Bool
    let waitForCleanup: @Sendable () async -> Void
    let admitCancellation: @Sendable (UUID) -> Bool
    let waitForDurableJobStart: @Sendable (UUID) async -> Bool
    let sessionIsCurrent: @Sendable (UUID) -> Bool
    let invalidateLiveInsertion: @Sendable () -> Void
    let waitForInsertion: @Sendable () async -> Void
    let cancelSpeech: @Sendable () -> Void
    let markInterrupted: @Sendable (UUID) throws -> Void
    let stopAudioAndDrain: @Sendable () async throws -> Void
    let flushAudioJournal: @Sendable () throws -> Void
    let cleanupSession: @Sendable (UUID) async -> Bool
    let finishJournal: @Sendable (UUID) -> Void
    let publishDiagnostic: @Sendable (String) -> Void
    let admitAbort: @Sendable (UUID?) -> SessionAbortAdmissionToken?
    let abortStillOwnsSession: @Sendable (SessionAbortAdmissionToken) -> Bool
    let clearAbortAdmission: @Sendable (SessionAbortAdmissionToken) -> Void
    let currentSoundFeedback: @Sendable () -> SoundFeedbackConfiguration?
    let markFailed: @Sendable (UUID, String) -> Void
    let persistFailed: @Sendable (UUID, String) throws -> Void
    let publishErrorStatus: @Sendable (UUID) -> Void
    let playFailureSound: @Sendable (SoundFeedbackConfiguration?) -> Void
}

/// Owns the asynchronous cancellation sequence while the synchronous state owner admits events.
actor DictationSessionLifecycleCoordinator {
    private struct RegisteredStartTask {
        let registrationID: UUID
        let task: Task<Void, Never>
    }

    private var startTasksBySessionID: [UUID: RegisteredStartTask] = [:]
    private let operations: DictationSessionLifecycleOperations

    init(
        operations: DictationSessionLifecycleOperations
    ) {
        self.operations = operations
    }

    func registerStartTask(
        for sessionID: UUID,
        operation: @escaping @Sendable () async -> Void
    ) {
        let registrationID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runStartTask(
                for: sessionID,
                registrationID: registrationID,
                operation: operation)
        }
        startTasksBySessionID[sessionID] = RegisteredStartTask(
            registrationID: registrationID,
            task: task)
    }

    private func runStartTask(
        for sessionID: UUID,
        registrationID: UUID,
        operation: @Sendable () async -> Void
    ) async {
        guard startTasksBySessionID[sessionID]?.registrationID == registrationID else { return }
        await operation()
        removeStartTask(for: sessionID, registrationID: registrationID)
    }

    @discardableResult
    func cancelStartTask(for sessionID: UUID) -> Bool {
        guard let registeredTask = startTasksBySessionID[sessionID] else { return false }
        registeredTask.task.cancel()
        return true
    }

    func waitForStartTask(for sessionID: UUID) async {
        guard let registeredTask = startTasksBySessionID[sessionID] else { return }
        await registeredTask.task.value
        removeStartTask(for: sessionID, registrationID: registeredTask.registrationID)
    }

    private func removeStartTask(for sessionID: UUID, registrationID: UUID) {
        guard startTasksBySessionID[sessionID]?.registrationID == registrationID else { return }
        startTasksBySessionID[sessionID] = nil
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
        let hadStartTask = cancelStartTask(for: sessionID)
        operations.cancelSpeech()

        let waitedForDurableJobStart = await operations.waitForDurableJobStart(sessionID)
        if waitedForDurableJobStart, !operations.sessionIsCurrent(sessionID) {
            return true
        }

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

    func abort(reason: String, requiredActiveSession: UUID?) async {
        guard let admission = operations.admitAbort(requiredActiveSession) else { return }
        let sessionID = admission.sessionID
        operations.invalidateLiveInsertion()
        await operations.waitForInsertion()

        guard operations.abortStillOwnsSession(admission) else {
            operations.clearAbortAdmission(admission)
            return
        }

        let feedback = operations.currentSoundFeedback()
        operations.markFailed(sessionID, reason)
        do {
            try operations.persistFailed(sessionID, reason)
        } catch {
            operations.publishDiagnostic(
                "Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        operations.cancelSpeech()
        operations.publishErrorStatus(sessionID)

        guard await operations.cleanupSession(sessionID) else {
            operations.clearAbortAdmission(admission)
            return
        }
        operations.finishJournal(sessionID)
        operations.publishDiagnostic(reason)
        operations.playFailureSound(feedback)
        operations.clearAbortAdmission(admission)
    }
}
