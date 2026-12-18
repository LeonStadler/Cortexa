import Foundation
import SessionCore

struct DictationSessionLifecycleOperations: Sendable {
    let cleanupIsActive: @Sendable () -> Bool
    let waitForCleanup: @Sendable () async -> Void
    let stopActiveSession: @Sendable (UUID) async -> Void
    let startSession: @Sendable (DictationStartOptions) async -> Void
    let publishStatus: @Sendable (DictationRuntimeStatus, UUID) -> Void
    let publishDebug: @Sendable (String) -> Void
    let waitForJournalFinish: @Sendable () async -> Void
    let admitCancellation: @Sendable (UUID) -> Bool
    let waitForDurableJobStart: @Sendable (UUID) async -> Bool
    let sessionIsCurrent: @Sendable (UUID) -> Bool
    let invalidateLiveInsertion: @Sendable () -> Void
    let waitForInsertion: @Sendable () async -> Void
    let cancelSpeech: @Sendable (UUID) -> Void
    let markInterrupted: @Sendable (UUID) throws -> Void
    let stopAudioAndDrain: @Sendable () async throws -> Void
    let waitForCaptureStartCompletion: @Sendable (UUID) async -> Void
    let flushAudioJournal: @Sendable () throws -> Void
    let cleanupSession: @Sendable (UUID) async -> Bool
    let finishJournal: @Sendable (UUID) -> Void
    let publishDiagnostic: @Sendable (String) -> Void
}

/// Owns the asynchronous cancellation sequence while the synchronous state owner admits events.
actor DictationSessionLifecycleCoordinator {
    private struct RegisteredStartTask {
        let registrationID: UUID
        let task: Task<Void, Never>
    }

    private var startTasksBySessionID: [UUID: RegisteredStartTask] = [:]
    private let operations: DictationSessionLifecycleOperations
    private let commandState: DictationSessionOwner

    init(
        operations: DictationSessionLifecycleOperations,
        commandState: DictationSessionOwner
    ) {
        self.operations = operations
        self.commandState = commandState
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

    func prepareForTermination(decision: SessionTerminationDecision) async {
        switch decision {
        case let .stopActiveSession(sessionID):
            await operations.stopActiveSession(sessionID)
        case let .cancelStartingSession(sessionID), let .cancelActiveSession(sessionID):
            _ = await cancel(sessionID: sessionID)
            await waitForStartTask(for: sessionID)
        case .waitForCleanup:
            break
        }

        await operations.waitForCleanup()
        await operations.waitForJournalFinish()
    }

    func finishBeforeTermination() async {
        await commandState.waitForAbortCompletion()
        await prepareForTermination(decision: commandState.finishBeforeTerminationDecision())
        await commandState.waitForAbortCompletion()
    }

    func saveBeforeTermination() async {
        await commandState.waitForAbortCompletion()
        await prepareForTermination(decision: commandState.saveBeforeTerminationDecision())
        await commandState.waitForAbortCompletion()
    }

    func toggle(decision: SessionToggleDecision, options: DictationStartOptions) async {
        switch decision {
        case let .cancelStart(sessionID):
            guard await cancel(sessionID: sessionID) else {
                operations.publishDiagnostic("Der Diktatabschluss läuft bereits.")
                return
            }
            operations.publishStatus(.idle, sessionID)
            operations.publishDiagnostic("Start wurde abgebrochen.")
        case let .stop(sessionID):
            Task { [operations] in
                await operations.stopActiveSession(sessionID)
            }
        case .start:
            await operations.startSession(options)
        case .ignore:
            return
        }
    }

    func toggle(options: DictationStartOptions) async {
        await toggle(decision: commandState.toggleDecision(), options: options)
    }

    func cancelCurrentSession(decision: SessionCancelDecision) async {
        switch decision {
        case .missingSessionID:
            operations.publishDebug("dictation.cancel.begin")
        case .notRunning:
            operations.publishDiagnostic(DictationRuntimeError.notRunning.localizedDescription)
        case let .cancel(sessionID):
            operations.publishDebug("dictation.cancel.begin")
            guard await cancel(sessionID: sessionID) else {
                operations.publishDiagnostic("Der Diktatabschluss läuft bereits.")
                return
            }
            operations.publishStatus(.idle, sessionID)
            operations.publishDiagnostic("Diktat wurde abgebrochen.")
            operations.publishDebug("dictation.cancel.completed")
        }
    }

    func cancelCurrentSession() async {
        await cancelCurrentSession(decision: commandState.cancelDecision())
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
        operations.cancelSpeech(sessionID)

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

        await operations.waitForCaptureStartCompletion(sessionID)
        guard operations.sessionIsCurrent(sessionID) else { return true }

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
