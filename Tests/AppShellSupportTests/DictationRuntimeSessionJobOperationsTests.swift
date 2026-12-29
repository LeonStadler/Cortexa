import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class DictationRuntimeSessionJobOperationsTests: XCTestCase {
    func testFinalResultAndDiscardForwardAudioRemovalDiagnostics() throws {
        let store = SessionJobOperationsStoreSpy()
        let diagnostics = LockedSessionJobDiagnostics()
        let operations = DictationRuntimeSessionJobOperations(
            store: store,
            publishDiagnostic: { diagnostics.append($0) },
            publishDebug: { _ in })
        let sessionID = UUID()

        let resultID = try operations.persistFinalResult("final transcript", sessionID: sessionID)
        try operations.discardActiveJob(sessionID: sessionID)

        XCTAssertEqual(resultID?.id, store.resultID)
        XCTAssertEqual(resultID?.deliveryStatus, .pending)
        XCTAssertEqual(store.persistedTranscript, "final transcript")
        XCTAssertEqual(store.persistedSessionID, sessionID)
        XCTAssertEqual(store.discardedSessionID, sessionID)
        XCTAssertEqual(
            diagnostics.values,
            [
                "Verarbeitetes Audio konnte nicht entfernt werden: audio removal failed",
                "Verarbeitetes Audio konnte nicht entfernt werden: audio removal failed"
            ])
    }

    func testTransitionForwardsAllPersistenceFields() throws {
        let store = SessionJobOperationsStoreSpy()
        let operations = DictationRuntimeSessionJobOperations(
            store: store,
            publishDiagnostic: { _ in },
            publishDebug: { _ in })
        let sessionID = UUID()

        try operations.transition(
            sessionID: sessionID,
            jobState: .failed,
            attemptState: .failed,
            checkpointStage: "finalize",
            failureMessage: "transcription failed")

        XCTAssertEqual(store.transitionSessionID, sessionID)
        XCTAssertEqual(store.transitionJobState, .failed)
        XCTAssertEqual(store.transitionAttemptState, .failed)
        XCTAssertEqual(store.transitionCheckpointStage, "finalize")
        XCTAssertEqual(store.transitionFailureMessage, "transcription failed")
    }
}

private final class SessionJobOperationsStoreSpy: DictationSessionJobStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let storedResultID = UUID()
    private var storedPersistedTranscript: String?
    private var storedPersistedSessionID: UUID?
    private var storedDiscardedSessionID: UUID?
    private var storedTransitionSessionID: UUID?
    private var storedTransitionJobState: DictationJobState?
    private var storedTransitionAttemptState: ProcessingAttemptState?
    private var storedTransitionCheckpointStage: String?
    private var storedTransitionFailureMessage: String?

    var activeJobIdentity: ActiveDictationJobIdentity? { nil }
    var resultID: UUID { storedResultID }
    var persistedTranscript: String? { lock.synchronized { storedPersistedTranscript } }
    var persistedSessionID: UUID? { lock.synchronized { storedPersistedSessionID } }
    var discardedSessionID: UUID? { lock.synchronized { storedDiscardedSessionID } }
    var transitionSessionID: UUID? { lock.synchronized { storedTransitionSessionID } }
    var transitionJobState: DictationJobState? { lock.synchronized { storedTransitionJobState } }
    var transitionAttemptState: ProcessingAttemptState? { lock.synchronized { storedTransitionAttemptState } }
    var transitionCheckpointStage: String? { lock.synchronized { storedTransitionCheckpointStage } }
    var transitionFailureMessage: String? { lock.synchronized { storedTransitionFailureMessage } }

    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping DictationAudioJournalFailureHandler
    ) throws -> UUID {
        return storedResultID
    }

    func transition(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String?,
        failureMessage: String?
    ) throws {
        lock.synchronized {
            storedTransitionSessionID = sessionID
            storedTransitionJobState = jobState
            storedTransitionAttemptState = attemptState
            storedTransitionCheckpointStage = checkpointStage
            storedTransitionFailureMessage = failureMessage
        }
    }

    func persistASRCheckpoint(sessionID: UUID, transcript: String, recognizedLanguageCode: String?) throws {}

    func persistFinalResult(
        _ transcript: String,
        sessionID: UUID,
        onAudioRemovalFailure: (Error) -> Void
    ) throws -> DictationResultRevision? {
        lock.synchronized {
            storedPersistedTranscript = transcript
            storedPersistedSessionID = sessionID
        }
        onAudioRemovalFailure(NSError(domain: "SessionJobOperationsTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "audio removal failed"
        ]))
        return DictationResultRevision(
            id: storedResultID, jobID: storedResultID, attemptID: storedResultID,
            version: 1, transcript: transcript, createdAt: Date(), isActive: true,
            deliveryStatus: .pending, deliveryFailureDetail: nil)
    }

    func finalizeDeliveryStatus(revisionID: UUID, status: DictationDeliveryStatus, failureDetail: String?) throws {}

    func discardActiveJob(sessionID: UUID, onAudioRemovalFailure: (Error) -> Void) throws {
        lock.synchronized { storedDiscardedSessionID = sessionID }
        onAudioRemovalFailure(NSError(domain: "SessionJobOperationsTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "audio removal failed"
        ]))
    }
}

private extension NSLock {
    func synchronized<Value>(_ operation: () throws -> Value) rethrows -> Value {
        lock()
        defer { unlock() }
        return try operation()
    }
}

private final class LockedSessionJobDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [String] = []

    var values: [String] { lock.synchronized { storedValues } }

    func append(_ value: String) {
        lock.synchronized { storedValues.append(value) }
    }
}
