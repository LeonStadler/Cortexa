import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import JobPersistence

struct DictationStopRecoveryCandidate {
    let mode: DictationMode?
    let text: String
    let languageCode: String
}

struct DictationSessionStopOperations {
    let admitStop: (UUID) -> Bool
    let publishStopBegin: () -> Void
    let finalize: (UUID) async throws -> DictationFinalTextResult
    let ensureSessionActive: (UUID) throws -> Void
    let isSessionCurrent: (UUID) -> Bool
    let shouldDiscardTranscript: (String) -> Bool
    let discardDurableJob: (UUID) throws -> Void
    let persistFinalResult: (String, UUID) throws -> DictationResultRevision?
    let finalizeDeliveryStatus: (UUID, DictationDeliveryStatus, String?) throws -> Void
    let deliverFinalText: (String) async -> FinalTranscriptDeliveryOutcome
    let finishSessionDelivery: (FinalTranscriptDeliveryOutcome, UUID) -> Void
    let publishTranscript: (String) -> Void
    let publishStatusIdle: (UUID) -> Void
    let publishDiagnostic: (String) -> Void
    let currentSoundFeedback: (UUID) -> SoundFeedbackConfiguration?
    let playStoppedSound: (SoundFeedbackConfiguration?) -> Void
    let emitProcessingDiagnostic: (AIProcessingOutcome) -> Void
    let finalEventMode: (UUID) -> DictationMode
    let publishFinalTranscript: (FinalTranscriptEvent) -> Void
    let publishDebug: (String) -> Void
    let beginStopFailureRecovery: (UUID, String) -> Bool
    let persistInterrupted: (UUID) throws -> Void
    let persistFailure: (UUID, String) throws -> Void
    let recoveryCandidate: (UUID) -> DictationStopRecoveryCandidate?
    let cleanupSession: (UUID) async -> Void
    let finishJournal: (UUID) -> Void
    let abortSession: (String, UUID?) async -> Void
}

/// Owns stop admission and the final-result, delivery, failure and cleanup sequence.
final class DictationSessionStopCoordinator {
    private let operations: DictationSessionStopOperations

    init(operations: DictationSessionStopOperations) {
        self.operations = operations
    }

    func stop(sessionID: UUID) async {
        guard operations.admitStop(sessionID) else { return }
        operations.publishStopBegin()

        do {
            let finalProcessing = try await operations.finalize(sessionID)
            try operations.ensureSessionActive(sessionID)
            let finalText = finalProcessing.transcript

            if operations.shouldDiscardTranscript(finalText) {
                try operations.discardDurableJob(sessionID)
                operations.publishTranscript("")
                operations.publishStatusIdle(sessionID)
                operations.publishDiagnostic(
                    "Kein verwertbares Sprachsignal erkannt. Das Transkript wurde verworfen.")
                operations.playStoppedSound(operations.currentSoundFeedback(sessionID))
                operations.finishSessionDelivery(.historyOnlyNoTarget, sessionID)
                await operations.cleanupSession(sessionID)
                return
            }

            try operations.ensureSessionActive(sessionID)
            let resultRevision = try operations.persistFinalResult(finalText, sessionID)
            let deliveryOutcome = await operations.deliverFinalText(finalText)
            if let resultRevision {
                do {
                    try operations.finalizeDeliveryStatus(
                        resultRevision.id,
                        deliveryOutcome.persistedStatus,
                        deliveryOutcome.persistedFailureDetail)
                } catch {
                    operations.publishDiagnostic(
                        "Zustellergebnis konnte nicht dauerhaft gespeichert werden. Es wird nach Neustart als unklar angezeigt: \(error.localizedDescription)")
                }
            }
            try operations.ensureSessionActive(sessionID)
            operations.finishSessionDelivery(deliveryOutcome, sessionID)

            operations.publishTranscript(finalText)
            operations.emitProcessingDiagnostic(finalProcessing.processingOutcome)
            let mode = operations.finalEventMode(sessionID)
            operations.publishFinalTranscript(
                FinalTranscriptEvent(
                    text: finalText,
                    languageCode: finalProcessing.languageCode,
                    mode: mode,
                    deliveryOutcome: deliveryOutcome,
                    jobID: resultRevision?.jobID))
            operations.publishStatusIdle(sessionID)
            operations.publishDiagnostic("Letztes Transkript verarbeitet.")
            operations.playStoppedSound(operations.currentSoundFeedback(sessionID))
            operations.publishDebug(
                "dictation.stop.completed textLength=\(finalText.count) delivery=\(String(describing: deliveryOutcome))")
        } catch {
            guard operations.isSessionCurrent(sessionID) else { return }
            if error is CancellationError {
                do {
                    try operations.persistInterrupted(sessionID)
                } catch {
                    operations.publishDiagnostic(
                        "Abbruchstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
                }
                await operations.cleanupSession(sessionID)
                operations.finishJournal(sessionID)
                return
            }

            guard operations.beginStopFailureRecovery(sessionID, error.localizedDescription) else { return }
            do {
                try operations.persistFailure(sessionID, error.localizedDescription)
            } catch {
                operations.publishDiagnostic(
                    "Fehlerstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
            }
            if recoverTranscriptAfterStopFailure(error, sessionID: sessionID) {
                await operations.cleanupSession(sessionID)
                operations.finishJournal(sessionID)
                return
            }
            await operations.abortSession(
                "Stop failed: \(error.localizedDescription)", sessionID)
            return
        }

        await operations.cleanupSession(sessionID)
    }

    private func recoverTranscriptAfterStopFailure(_ error: Error, sessionID: UUID) -> Bool {
        guard let candidate = operations.recoveryCandidate(sessionID),
              candidate.mode == .streaming else { return false }
        let text = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        let resultRevision: DictationResultRevision
        do {
            guard let persistedRevision = try operations.persistFinalResult(text, sessionID) else {
                operations.publishDiagnostic(
                    "Geretteter Text konnte nicht dauerhaft gespeichert werden; der Diktatjob bleibt zur Wiederherstellung erhalten.")
                return false
            }
            resultRevision = persistedRevision
        } catch {
            operations.publishDiagnostic(
                "Geretteter Text konnte nicht in SQLite gesichert werden: \(error.localizedDescription)")
            return false
        }
        do {
            try operations.finalizeDeliveryStatus(resultRevision.id, .notRequested, nil)
        } catch {
            operations.publishDiagnostic(
                "Der gerettete Text ist gespeichert, aber sein Zustand 'Nur Verlauf' konnte nicht abgeschlossen werden; nach Neustart wird der Zustellausgang als unklar angezeigt: \(error.localizedDescription)")
        }

        operations.publishTranscript(text)
        operations.publishFinalTranscript(
            FinalTranscriptEvent(
                text: text,
                languageCode: candidate.languageCode,
                mode: .streaming,
                deliveryOutcome: .historyOnlyNoTarget,
                jobID: resultRevision.jobID))
        operations.publishStatusIdle(sessionID)
        operations.publishDiagnostic(
            "ASR-Finalisierung fehlgeschlagen. Letzter stabiler Live-Text wurde in der History gesichert.")
        operations.playStoppedSound(operations.currentSoundFeedback(sessionID))
        operations.publishDebug(
            "dictation.stop.recovered_from_error reason=\(error.localizedDescription) chars=\(text.count)")
        return true
    }
}
