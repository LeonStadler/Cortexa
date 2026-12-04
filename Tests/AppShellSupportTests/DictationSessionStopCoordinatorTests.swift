import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class DictationSessionStopCoordinatorTests: XCTestCase {
    func testSuccessfulStopPersistsBeforeDeliveryThenCleansUp() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in true })

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, [
            "admit-stop", "stop-begin", "finalize", "ensure", "discard-check", "ensure",
            "persist", "deliver", "finalize-delivery", "ensure",
            "finish-delivery", "transcript", "processing-diagnostic", "final-event", "idle",
            "diagnostic", "sound", "debug", "cleanup"
        ])
    }

    func testDiscardedTranscriptSkipsPersistenceAndDelivery() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in true },
            discardTranscript: true)

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, [
            "admit-stop", "stop-begin", "finalize", "ensure", "discard-check", "discard",
            "transcript", "idle", "diagnostic",
            "sound", "finish-delivery", "cleanup"
        ])
    }

    func testCancellationPersistsInterruptedStateAndCleansUpWithoutFailure() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in true },
            finalizationError: CancellationError())

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, [
            "admit-stop", "stop-begin", "finalize", "current", "persist-interrupted", "cleanup",
            "finish-journal"
        ])
    }

    func testFailureRecoversStableStreamingTextInsteadOfAborting() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in true },
            finalizationError: StopCoordinatorTestError.failed,
            recoveryCandidate: DictationStopRecoveryCandidate(
                mode: .streaming,
                text: "  last stable text  ",
                languageCode: "de"))

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, [
            "admit-stop", "stop-begin", "finalize", "current", "mark-failed", "persist-failure",
            "recovery-candidate",
            "persist", "finalize-delivery", "transcript", "final-event", "idle", "diagnostic", "sound", "debug",
            "cleanup", "finish-journal"
        ])
    }

    func testFailureWithoutRecoveryCandidateUsesLifecycleAbort() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in true },
            finalizationError: StopCoordinatorTestError.failed)

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, [
            "admit-stop", "stop-begin", "finalize", "current", "mark-failed", "persist-failure",
            "recovery-candidate", "abort"
        ])
    }

    func testStaleSessionAfterDeliveryDoesNotPublishResultOrCleanupNewSession() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in true },
            currentSessionAfterDelivery: false)

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, [
            "admit-stop", "stop-begin", "finalize", "ensure", "discard-check", "ensure", "persist",
            "deliver", "finalize-delivery", "ensure", "current"
        ])
    }

    func testRejectedStopDoesNotRunFinalization() async {
        let sessionID = UUID()
        let recorder = StopOperationRecorder()
        let coordinator = makeCoordinator(
            sessionID: sessionID,
            recorder: recorder,
            admitStop: { _ in false })

        await coordinator.stop(sessionID: sessionID)

        XCTAssertEqual(recorder.values, ["admit-stop"])
    }

    private func makeCoordinator(
        sessionID: UUID,
        recorder: StopOperationRecorder,
        admitStop: @escaping (UUID) -> Bool,
        discardTranscript: Bool = false,
        finalizationError: Error? = nil,
        recoveryCandidate: DictationStopRecoveryCandidate? = nil,
        currentSessionAfterDelivery: Bool = true
    ) -> DictationSessionStopCoordinator {
        DictationSessionStopCoordinator(operations: DictationSessionStopOperations(
            admitStop: { receivedSessionID in
                XCTAssertEqual(receivedSessionID, sessionID)
                recorder.append("admit-stop")
                return admitStop(receivedSessionID)
            },
            publishStopBegin: { recorder.append("stop-begin") },
            finalize: { receivedSessionID in
                XCTAssertEqual(receivedSessionID, sessionID)
                recorder.append("finalize")
                if let finalizationError { throw finalizationError }
                return DictationFinalTextResult(
                    transcript: "final text",
                    languageCode: "en",
                    processingOutcome: .bypassed(text: "final text", reason: "Test"))
            },
            ensureSessionActive: { receivedSessionID in
                XCTAssertEqual(receivedSessionID, sessionID)
                recorder.append("ensure")
                if !currentSessionAfterDelivery, recorder.incrementEnsureCount() == 3 {
                    throw CancellationError()
                }
            },
            isSessionCurrent: { receivedSessionID in
                XCTAssertEqual(receivedSessionID, sessionID)
                recorder.append("current")
                return currentSessionAfterDelivery
            },
            shouldDiscardTranscript: { _ in
                recorder.append("discard-check")
                return discardTranscript
            },
            discardDurableJob: { _ in recorder.append("discard") },
            persistFinalResult: { _, _ in
                recorder.append("persist")
                return DictationResultRevision(
                    id: UUID(), jobID: UUID(), attemptID: UUID(), version: 1,
                    transcript: "final text", createdAt: Date(), isActive: true,
                    deliveryStatus: .pending, deliveryFailureDetail: nil)
            },
            finalizeDeliveryStatus: { _, _, _ in recorder.append("finalize-delivery") },
            deliverFinalText: { _ in
                recorder.append("deliver")
                return .copiedToClipboard
            },
            finishSessionDelivery: { _, _ in recorder.append("finish-delivery") },
            publishTranscript: { _ in recorder.append("transcript") },
            publishStatusIdle: { _ in recorder.append("idle") },
            publishDiagnostic: { _ in recorder.append("diagnostic") },
            currentSoundFeedback: { _ in nil },
            playStoppedSound: { _ in recorder.append("sound") },
            emitProcessingDiagnostic: { _ in recorder.append("processing-diagnostic") },
            finalEventMode: { _ in .finalize },
            publishFinalTranscript: { _ in recorder.append("final-event") },
            publishDebug: { _ in recorder.append("debug") },
            markSessionFailed: { _, _ in recorder.append("mark-failed") },
            persistInterrupted: { _ in recorder.append("persist-interrupted") },
            persistFailure: { _, _ in recorder.append("persist-failure") },
            recoveryCandidate: { _ in
                recorder.append("recovery-candidate")
                return recoveryCandidate
            },
            activeJobID: { _ in UUID() },
            cleanupSession: { _ in recorder.append("cleanup") },
            finishJournal: { _ in recorder.append("finish-journal") },
            abortSession: { _, _ in recorder.append("abort") }))
    }
}

private enum StopCoordinatorTestError: Error {
    case failed
}

private final class StopOperationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedValues: [String] = []
    private var ensureCount = 0

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedValues
    }

    func append(_ value: String) {
        lock.lock()
        recordedValues.append(value)
        lock.unlock()
    }

    func incrementEnsureCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        ensureCount += 1
        return ensureCount
    }
}
