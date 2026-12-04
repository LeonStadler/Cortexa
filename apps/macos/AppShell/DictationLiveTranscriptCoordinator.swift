import ASRCore
import DictationOrchestrationCore
import Foundation
import SessionCore

struct DictationLiveTranscriptAdmissionSnapshot: Sendable {
    let generation: UInt64
    let speechActivityDetected: Bool
    let hasLockedTarget: Bool
}

struct DictationLiveTranscriptOperations: Sendable {
    let speechActivityDetected: @Sendable () -> Bool
    let hasLockedTarget: @Sendable () -> Bool
    let currentGeneration: @Sendable () -> UInt64
    let makeRequest: @Sendable (
        LiveTranscriptUpdateCoordinator,
        PartialTranscript,
        UUID,
        UInt64
    ) -> LiveInsertionRequest?
    let submitRequest: @Sendable (LiveInsertionRequest) async -> Void
}

/// Owns the live-Partial path from session admission through ordered request submission.
/// Runtime callbacks provide audio, target, request-context, and ASR-delivery dependencies.
/// The injected session lock serializes access to `transcriptUpdates`; `submissionTaskLock`
/// separately protects the ordered task handle shared by callback and wait paths.
final class DictationLiveTranscriptCoordinator: @unchecked Sendable {
    private let sessionLock: NSLock
    private let sessionState: DictationSessionOwner
    private let insertionQueue: DictationTextInsertionQueue
    private let transcriptUpdates: LiveTranscriptUpdateCoordinator
    private let operations: DictationLiveTranscriptOperations
    private let submissionTaskLock = NSLock()
    private var latestSubmissionTask: Task<Void, Never>?

    init(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        insertionQueue: DictationTextInsertionQueue,
        transcriptUpdates: LiveTranscriptUpdateCoordinator,
        operations: DictationLiveTranscriptOperations
    ) {
        self.sessionLock = sessionLock
        self.sessionState = sessionState
        self.insertionQueue = insertionQueue
        self.transcriptUpdates = transcriptUpdates
        self.operations = operations
    }

    func handlePartial(_ partial: PartialTranscript, sessionID: UUID) {
        let initialSnapshot = sessionState.snapshot()
        guard initialSnapshot.sessionID == sessionID,
              initialSnapshot.state.isRunning,
              initialSnapshot.mode == .streamingInsert
        else { return }
        guard synchronized({
            sessionState.recordPartialTranscript(sessionID: sessionID, text: partial.text) == .applied
        }) else { return }

        let admission = synchronized { () -> (snapshot: DictationLiveTranscriptAdmissionSnapshot, partial: PartialTranscript)? in
            let current = sessionState.snapshot()
            guard current.sessionID == sessionID,
                  current.state.isRunning,
                  current.mode == .streamingInsert else { return nil }
            let snapshot = DictationLiveTranscriptAdmissionSnapshot(
                generation: operations.currentGeneration(),
                speechActivityDetected: operations.speechActivityDetected(),
                hasLockedTarget: operations.hasLockedTarget())
            guard LiveTranscriptAdmissionPolicy.shouldAcceptPartial(
                hasLockedTarget: snapshot.hasLockedTarget,
                speechActivityDetected: snapshot.speechActivityDetected),
                  let preparedPartial = transcriptUpdates.prepare(partial) else { return nil }
            return (snapshot, preparedPartial)
        }
        guard let (admissionSnapshot, preparedPartial) = admission else { return }

        insertionQueue.enqueue { [weak self] in
            guard let self else { return }
            let request = self.synchronized { () -> LiveInsertionRequest? in
                let current = self.sessionState.snapshot()
                guard current.sessionID == sessionID,
                      self.operations.currentGeneration() == admissionSnapshot.generation,
                      current.state.isRunning,
                      current.mode == .streamingInsert else { return nil }
                return self.operations.makeRequest(
                    self.transcriptUpdates,
                    preparedPartial,
                    sessionID,
                    admissionSnapshot.generation)
            }
            guard let request else { return }

            let previousSubmission = self.submissionTaskLock.synchronized {
                self.latestSubmissionTask
            }
            let submitRequest = self.operations.submitRequest
            let submission = Task {
                await previousSubmission?.value
                await submitRequest(request)
            }
            self.submissionTaskLock.synchronized {
                self.latestSubmissionTask = submission
            }
        }
    }

    func currentSubmissionTask() -> Task<Void, Never>? {
        submissionTaskLock.synchronized { latestSubmissionTask }
    }

    private func synchronized<T>(_ body: () -> T) -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return body()
    }
}

private extension NSLock {
    func synchronized<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
