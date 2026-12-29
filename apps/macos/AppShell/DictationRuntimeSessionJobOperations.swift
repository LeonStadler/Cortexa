import Foundation
import JobPersistence

/// Owns the runtime's narrow persistence calls for the active dictation job.
/// Admission and session locking remain in `DictationRuntime`.
struct DictationRuntimeSessionJobOperations {
    private let store: any DictationSessionJobStoring
    private let publishDiagnostic: (String) -> Void
    private let publishDebug: (String) -> Void

    init(
        store: any DictationSessionJobStoring,
        publishDiagnostic: @escaping (String) -> Void,
        publishDebug: @escaping (String) -> Void
    ) {
        self.store = store
        self.publishDiagnostic = publishDiagnostic
        self.publishDebug = publishDebug
    }

    func begin(
        configuration: DictationConfigurationSnapshot,
        runtimeMode: DictationMode,
        sessionID: UUID,
        onFailure: @escaping DictationAudioJournalFailureHandler
    ) throws -> UUID {
        let jobID = try store.begin(
            configuration: configuration,
            runtimeMode: runtimeMode,
            sessionID: sessionID,
            onFailure: onFailure)
        publishDebug("journal.started job=\(jobID.uuidString)")
        return jobID
    }

    func transition(
        sessionID: UUID,
        jobState: DictationJobState,
        attemptState: ProcessingAttemptState,
        checkpointStage: String?,
        failureMessage: String?
    ) throws {
        try store.transition(
            sessionID: sessionID,
            jobState: jobState,
            attemptState: attemptState,
            checkpointStage: checkpointStage,
            failureMessage: failureMessage)
    }

    func persistFinalResult(_ transcript: String, sessionID: UUID) throws -> DictationResultRevision? {
        try store.persistFinalResult(transcript, sessionID: sessionID) { [publishDiagnostic] error in
            publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    func finalizeDeliveryStatus(
        revisionID: UUID,
        status: DictationDeliveryStatus,
        failureDetail: String?
    ) throws {
        try store.finalizeDeliveryStatus(
            revisionID: revisionID,
            status: status,
            failureDetail: failureDetail)
    }

    func discardActiveJob(sessionID: UUID) throws {
        try store.discardActiveJob(sessionID: sessionID) { [publishDiagnostic] error in
            publishDiagnostic("Verarbeitetes Audio konnte nicht entfernt werden: \(error.localizedDescription)")
        }
    }
}
