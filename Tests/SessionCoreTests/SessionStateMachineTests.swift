#if canImport(XCTest)
import Foundation
import XCTest
@testable import SessionCore

final class SessionStateMachineTests: XCTestCase {
    func testSnapshotMarksOnlyStartingAndRunningSessionsActiveForCommands() {
        var machine = TranscriptionSessionStateMachine()
        XCTAssertFalse(machine.snapshot().hasActiveCommandSession)

        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        XCTAssertTrue(machine.snapshot().hasActiveCommandSession)

        machine.handle(.recordingStarted(sessionID: sessionID))
        XCTAssertTrue(machine.snapshot().hasActiveCommandSession)

        machine.handle(.stopRequested(sessionID: sessionID))
        XCTAssertTrue(machine.snapshot().hasActiveCommandSession)

        machine.handle(.finalSegment(sessionID: sessionID, text: "done"))
        XCTAssertTrue(machine.snapshot().hasActiveCommandSession)

        machine.handle(.insertSucceeded(sessionID: sessionID, operationID: UUID()))
        XCTAssertFalse(machine.snapshot().hasActiveCommandSession)
    }

    func testSessionStateActivityClassification() {
        let runningStates: [SessionState] = [
            .recording,
            .transcribingStreaming,
            .finalizing,
            .inserting,
        ]
        let inactiveStates: [SessionState] = [
            .idle,
            .armingTarget,
            .completed,
            .cancelled,
            .error(recoverable: false, message: "failed"),
        ]

        for state in runningStates {
            XCTAssertTrue(state.isRunning)
            XCTAssertFalse(state.isStarting)
        }
        for state in inactiveStates {
            XCTAssertFalse(state.isRunning)
        }

        XCTAssertTrue(SessionState.armingTarget.isStarting)
    }

    func testTogglePolicyStartsWhenSessionIsInactive() {
        let snapshot = SessionSnapshot(
            sessionID: nil,
            state: .idle,
            mode: nil,
            targetBindingID: nil,
            committedText: "",
            uncommittedTail: "")

        XCTAssertEqual(SessionCommandPolicy.toggle(for: snapshot), .start)
    }

    func testTogglePolicyCancelsTheMatchingStartingSession() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))

        XCTAssertEqual(
            SessionCommandPolicy.toggle(for: machine.snapshot()),
            .cancelStart(sessionID: sessionID))
    }

    func testTogglePolicyStopsRunningAndFinalizingSessions() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.recordingStarted(sessionID: sessionID))

        XCTAssertEqual(
            SessionCommandPolicy.toggle(for: machine.snapshot()),
            .stop(sessionID: sessionID))

        machine.handle(.stopRequested(sessionID: sessionID))
        XCTAssertEqual(machine.state, .finalizing)
        XCTAssertEqual(
            SessionCommandPolicy.toggle(for: machine.snapshot()),
            .stop(sessionID: sessionID))
    }

    func testTogglePolicyIgnoresActiveStatesWithoutSessionIdentity() {
        let startingSnapshot = SessionSnapshot(
            sessionID: nil,
            state: .armingTarget,
            mode: .streamingInsert,
            targetBindingID: nil,
            committedText: "",
            uncommittedTail: "")
        let runningSnapshot = SessionSnapshot(
            sessionID: nil,
            state: .recording,
            mode: .streamingInsert,
            targetBindingID: nil,
            committedText: "",
            uncommittedTail: "")

        XCTAssertEqual(SessionCommandPolicy.toggle(for: startingSnapshot), .ignore)
        XCTAssertEqual(SessionCommandPolicy.toggle(for: runningSnapshot), .ignore)
    }

    func testCancelPolicyRequiresAnActiveSessionAndIdentity() {
        let idleSnapshot = TranscriptionSessionStateMachine().snapshot()
        XCTAssertEqual(SessionCommandPolicy.cancel(for: idleSnapshot), .notRunning)

        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        XCTAssertEqual(
            SessionCommandPolicy.cancel(for: machine.snapshot()),
            .cancel(sessionID: sessionID))

        let inconsistentSnapshot = SessionSnapshot(
            sessionID: nil,
            state: .recording,
            mode: .finalizeInsert,
            targetBindingID: nil,
            committedText: "",
            uncommittedTail: "")
        XCTAssertEqual(
            SessionCommandPolicy.cancel(for: inconsistentSnapshot),
            .missingSessionID)
    }

    func testTerminationPolicyPreservesFinishAndSaveDecisions() {
        let idleSnapshot = TranscriptionSessionStateMachine().snapshot()
        XCTAssertEqual(
            SessionCommandPolicy.finishBeforeTermination(for: idleSnapshot),
            .waitForCleanup)
        XCTAssertEqual(
            SessionCommandPolicy.saveBeforeTermination(for: idleSnapshot),
            .waitForCleanup)

        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        XCTAssertEqual(
            SessionCommandPolicy.finishBeforeTermination(for: machine.snapshot()),
            .cancelStartingSession(sessionID: sessionID))
        XCTAssertEqual(
            SessionCommandPolicy.saveBeforeTermination(for: machine.snapshot()),
            .cancelActiveSession(sessionID: sessionID))

        machine.handle(.recordingStarted(sessionID: sessionID))
        XCTAssertEqual(
            SessionCommandPolicy.finishBeforeTermination(for: machine.snapshot()),
            .stopActiveSession(sessionID: sessionID))
        XCTAssertEqual(
            SessionCommandPolicy.saveBeforeTermination(for: machine.snapshot()),
            .cancelActiveSession(sessionID: sessionID))
    }

    func testTerminationPolicyWaitsWhenAnActiveSnapshotHasNoSessionID() {
        let inconsistentSnapshot = SessionSnapshot(
            sessionID: nil,
            state: .recording,
            mode: .streamingInsert,
            targetBindingID: nil,
            committedText: "",
            uncommittedTail: "")

        XCTAssertEqual(
            SessionCommandPolicy.finishBeforeTermination(for: inconsistentSnapshot),
            .waitForCleanup)
        XCTAssertEqual(
            SessionCommandPolicy.saveBeforeTermination(for: inconsistentSnapshot),
            .waitForCleanup)
    }

    func testFinalizationWorkIsAllowedOnlyDuringFinalizingAndInsertion() {
        XCTAssertTrue(SessionState.finalizing.allowsFinalizationWork)
        XCTAssertTrue(SessionState.inserting.allowsFinalizationWork)

        let inactiveStates: [SessionState] = [
            .idle,
            .armingTarget,
            .recording,
            .transcribingStreaming,
            .completed,
            .cancelled,
            .error(recoverable: true, message: "ASR failed"),
        ]
        for state in inactiveStates {
            XCTAssertFalse(state.allowsFinalizationWork, "Unexpected finalization permission for \(state).")
        }
    }

    func testFailedSessionRejectsLateFinalTranscript() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        machine.handle(.recordingStarted(sessionID: sessionID))
        machine.handle(.stopRequested(sessionID: sessionID))
        machine.handle(.sessionFailed(sessionID: sessionID, reason: "ASR failed"))

        XCTAssertEqual(
            machine.handle(.finalSegment(sessionID: sessionID, text: "late result")),
            .ignoredInvalidTransition)
        XCTAssertEqual(machine.state, .error(recoverable: true, message: "ASR failed"))
    }

    func testTargetBindingImmutable() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))

        let first = UUID()
        let second = UUID()

        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: first))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: second))

        XCTAssertEqual(machine.targetBindingID, first)
    }

    func testStartTaskIsAcceptedOnlyForMatchingArmingSession() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))

        XCTAssertTrue(machine.snapshot().acceptsStartTask(sessionID: sessionID))
        XCTAssertFalse(machine.snapshot().acceptsStartTask(sessionID: UUID()))

        machine.handle(.cancelRequested(sessionID: sessionID))
        XCTAssertFalse(machine.snapshot().acceptsStartTask(sessionID: sessionID))
    }

    func testStartTaskIsRejectedAfterSessionStartsRecording() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        machine.handle(.recordingStarted(sessionID: sessionID))

        XCTAssertFalse(machine.snapshot().acceptsStartTask(sessionID: sessionID))
    }

    func testCommittedTextAppendOnly() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID()))
        machine.handle(.audioChunk(sessionID: sessionID))

        machine.handle(.stableCommit(sessionID: sessionID, committedPrefix: "hello", tail: " wor"))
        machine.handle(.stableCommit(sessionID: sessionID, committedPrefix: "hel", tail: " x"))

        XCTAssertEqual(machine.committedText, "hello")
        XCTAssertEqual(machine.uncommittedTail, " x")
    }

    func testInsertIdempotent() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID()))
        machine.handle(.stopRequested(sessionID: sessionID))
        machine.handle(.finalSegment(sessionID: sessionID, text: "done"))

        let operationID = UUID()
        machine.handle(.insertSucceeded(sessionID: sessionID, operationID: operationID))
        machine.handle(.insertFailed(sessionID: sessionID, operationID: operationID, reason: "should be ignored"))

        XCTAssertEqual(machine.state, .completed)
    }

    func testDuplicateStopIsRejectedWhileFinalizeIsAlreadyInProgress() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID()))
        machine.handle(.recordingStarted(sessionID: sessionID))
        machine.handle(.stopRequested(sessionID: sessionID))

        XCTAssertEqual(
            machine.handle(.stopRequested(sessionID: sessionID)),
            .ignoredInvalidTransition)
        XCTAssertEqual(machine.state, .finalizing)
    }

    func testFinalSegmentStreamingKeepsUncommittedTail() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID()))
        machine.handle(.stopRequested(sessionID: sessionID))
        machine.handle(.finalSegment(sessionID: sessionID, text: "tail"))

        XCTAssertEqual(machine.state, .inserting)
        XCTAssertEqual(machine.committedText, "")
        XCTAssertEqual(machine.uncommittedTail, "tail")
    }

    func testFinalSegmentFinalizeModeStoresCommittedText() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID()))
        machine.handle(.stopRequested(sessionID: sessionID))
        machine.handle(.finalSegment(sessionID: sessionID, text: "payload"))

        XCTAssertEqual(machine.state, .inserting)
        XCTAssertEqual(machine.committedText, "payload")
        XCTAssertEqual(machine.uncommittedTail, "")
    }

    func testPermissionRevocationCreatesRecoverableError() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.permissionChanged(sessionID: sessionID, granted: false))

        XCTAssertEqual(machine.state, .error(recoverable: true, message: "Required permission was revoked"))
    }

    func testAudioInterruptionDuringTranscribingSetsErrorState() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID()))
        machine.handle(.audioChunk(sessionID: sessionID))

        machine.handle(.audioInterrupted(sessionID: sessionID, reason: "noise"))

        XCTAssertEqual(machine.state, .error(recoverable: true, message: "Audio interruption: noise"))
        XCTAssertTrue(machine.state.isAbortable)
    }

    func testTerminalStatesAreNotAbortable() {
        XCTAssertFalse(SessionState.idle.isAbortable)
        XCTAssertFalse(SessionState.cancelled.isAbortable)
        XCTAssertFalse(SessionState.completed.isAbortable)
        XCTAssertFalse(SessionState.error(recoverable: false, message: "fatal").isAbortable)
    }

    func testResetClearsInsertedOperationIDsForNextSession() {
        var machine = TranscriptionSessionStateMachine()
        let operationID = UUID()
        let firstSessionID = UUID()

        machine.handle(.startRequested(sessionID: firstSessionID, mode: .finalizeInsert))
        machine.handle(.targetCaptured(sessionID: firstSessionID, bindingID: UUID()))
        machine.handle(.stopRequested(sessionID: firstSessionID))
        machine.handle(.finalSegment(sessionID: firstSessionID, text: "done"))
        machine.handle(.insertSucceeded(sessionID: firstSessionID, operationID: operationID))

        machine.reset()

        let secondSessionID = UUID()
        machine.handle(.startRequested(sessionID: secondSessionID, mode: .finalizeInsert))
        machine.handle(.targetCaptured(sessionID: secondSessionID, bindingID: UUID()))
        machine.handle(.stopRequested(sessionID: secondSessionID))
        machine.handle(.finalSegment(sessionID: secondSessionID, text: "done again"))
        machine.handle(.insertSucceeded(sessionID: secondSessionID, operationID: operationID))

        XCTAssertEqual(machine.state, .completed)
    }

    func testLateEventsFromPreviousSessionAreIgnored() {
        var machine = TranscriptionSessionStateMachine()
        let firstSessionID = UUID()
        machine.handle(.startRequested(sessionID: firstSessionID, mode: .streamingInsert))
        machine.handle(.targetCaptured(sessionID: firstSessionID, bindingID: UUID()))
        machine.reset()

        let secondSessionID = UUID()
        machine.handle(.startRequested(sessionID: secondSessionID, mode: .streamingInsert))
        let disposition = machine.handle(.audioInterrupted(sessionID: firstSessionID, reason: "late"))

        XCTAssertEqual(disposition, .ignoredStaleSession)
        XCTAssertEqual(machine.state, .armingTarget)
        XCTAssertEqual(machine.snapshot().sessionID, secondSessionID)
    }

    func testCancelIsTerminalUntilReset() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))

        XCTAssertEqual(machine.handle(.cancelRequested(sessionID: sessionID)), .applied)
        XCTAssertEqual(machine.handle(.targetCaptured(sessionID: sessionID, bindingID: UUID())), .ignoredInvalidTransition)
        XCTAssertEqual(machine.state, .cancelled)
    }

    func testRecordingStartedIsRejectedWhenCancelWinsTheStartRace() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.cancelRequested(sessionID: sessionID))

        XCTAssertEqual(
            machine.handle(.recordingStarted(sessionID: sessionID)),
            .ignoredInvalidTransition)
        XCTAssertEqual(machine.state, .cancelled)
    }

    func testTargetAvailabilityIsRejectedAfterCancelWinsTheStartRace() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.cancelRequested(sessionID: sessionID))

        XCTAssertEqual(
            machine.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: UUID())),
            .ignoredInvalidTransition)
        XCTAssertEqual(machine.state, .cancelled)
        XCTAssertNil(machine.targetBindingID)
    }

    func testStartWhileActiveIsRejectedWithoutReplacingSession() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))

        XCTAssertEqual(machine.handle(.startRequested(sessionID: UUID(), mode: .finalizeInsert)), .ignoredInvalidTransition)
        XCTAssertEqual(machine.snapshot().sessionID, sessionID)
        XCTAssertEqual(machine.mode, .streamingInsert)
    }

    func testRecordingCanStartWithoutTargetAndBindOneLater() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        let bindingID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        machine.handle(.modeResolved(sessionID: sessionID, mode: .finalizeInsert))
        machine.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: nil))

        XCTAssertEqual(machine.handle(.recordingStarted(sessionID: sessionID)), .applied)
        XCTAssertEqual(machine.state, .recording)
        XCTAssertNil(machine.targetBindingID)

        XCTAssertEqual(
            machine.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID)),
            .applied)
        XCTAssertEqual(machine.state, .recording)
        XCTAssertEqual(machine.targetBindingID, bindingID)
        XCTAssertEqual(machine.mode, .finalizeInsert)
    }

    func testAudioBeforeRecordingStartedIsRejected() {
        var machine = TranscriptionSessionStateMachine()
        let sessionID = UUID()
        machine.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))

        XCTAssertEqual(
            machine.handle(.audioChunk(sessionID: sessionID)),
            .ignoredInvalidTransition)
        XCTAssertEqual(machine.state, .armingTarget)
    }
}
#endif
