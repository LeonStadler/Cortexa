import DictationOrchestrationCore
import Foundation
import SessionCore

struct DictationFinalizationSessionAdapter: DictationFinalizationSession {
    private let sessionState: DictationSessionOwner

    init(sessionState: DictationSessionOwner) {
        self.sessionState = sessionState
    }

    func status(sessionID: UUID) -> DictationFinalizationSessionStatus {
        let snapshot = sessionState.snapshot()
        guard snapshot.sessionID == sessionID else { return .unavailable }
        if snapshot.state == .cancelled { return .cancelled }
        return snapshot.state == .finalizing ? .finalizing : .unavailable
    }

    func applyFinalText(_ text: String, sessionID: UUID) -> Bool {
        sessionState.handle(
            .finalSegment(sessionID: sessionID, text: text),
            forSessionID: sessionID) == .applied
    }
}
