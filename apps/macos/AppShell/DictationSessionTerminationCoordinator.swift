import Foundation
import SessionCore

struct DictationSessionTerminationOperations {
    let stopActiveSession: (UUID) async -> Void
    let cancelSession: (UUID) async -> Void
    let waitForStartTask: (UUID) async -> Void
    let waitForCleanup: () async -> Void
    let waitForJournalFinish: () async -> Void
}

/// Executes the quit action selected from a single, pre-await session snapshot.
struct DictationSessionTerminationCoordinator {
    private let operations: DictationSessionTerminationOperations

    init(operations: DictationSessionTerminationOperations) {
        self.operations = operations
    }

    func prepareForTermination(decision: SessionTerminationDecision) async {
        switch decision {
        case let .stopActiveSession(sessionID):
            await operations.stopActiveSession(sessionID)
        case let .cancelStartingSession(sessionID), let .cancelActiveSession(sessionID):
            await operations.cancelSession(sessionID)
            await operations.waitForStartTask(sessionID)
        case .waitForCleanup:
            break
        }

        await operations.waitForCleanup()
        await operations.waitForJournalFinish()
    }
}
