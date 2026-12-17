import Foundation
import XCTest
@testable import SessionCore

final class SynchronizedSessionStateTests: XCTestCase {
    func testAbortCompletionWaitersResumeAfterReservationRelease() async throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        let token = try XCTUnwrap(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))
        let waiters = (0..<3).map { _ in Task { await state.waitForAbortCompletion() } }
        XCTAssertTrue(state.releaseAbortAdmission(token))
        for waiter in waiters { await waiter.value }
        await state.waitForAbortCompletion()
        XCTAssertFalse(state.hasAbortAdmission)
    }
    func testHandleAndSnapshotExposeOneConsistentSessionState() {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        let bindingID = UUID()

        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(
            state.handle(.targetCaptured(sessionID: sessionID, bindingID: bindingID)),
            .applied)

        let snapshot = state.snapshot()
        XCTAssertEqual(snapshot.sessionID, sessionID)
        XCTAssertEqual(snapshot.state, .recording)
        XCTAssertEqual(snapshot.mode, .streamingInsert)
        XCTAssertEqual(snapshot.targetBindingID, bindingID)
    }

    func testResetClearsSessionAndAllowsNewStart() {
        let state = SynchronizedSessionState()
        let firstID = UUID()
        let secondID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: firstID, mode: .finalizeInsert)),
            .applied)

        state.reset()

        XCTAssertNil(state.snapshot().sessionID)
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: secondID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(state.snapshot().sessionID, secondID)
    }

    func testSessionBoundResetRunsContextCleanupAndPreservesAbortReservation() throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        let admission = try XCTUnwrap(
            state.reserveAbort(sessionID: sessionID, condition: .currentSession))
        var resetContextSessionID: UUID?

        XCTAssertTrue(state.reset(sessionID: sessionID) { snapshot in
            resetContextSessionID = snapshot.sessionID
        })

        XCTAssertEqual(resetContextSessionID, sessionID)
        XCTAssertNil(state.snapshot().sessionID)
        XCTAssertTrue(state.hasAbortAdmission)
        XCTAssertFalse(state.abortAdmissionIsCurrent(admission))
        XCTAssertTrue(state.releaseAbortAdmission(admission))
        XCTAssertFalse(state.hasAbortAdmission)
    }

    func testSessionBoundResetRejectsStaleSessionWithoutRunningContextCleanup() {
        let state = SynchronizedSessionState()
        let currentSessionID = UUID()
        let staleSessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: currentSessionID, mode: .finalizeInsert)),
            .applied)
        var didResetContext = false

        XCTAssertFalse(state.reset(sessionID: staleSessionID) { _ in
            didResetContext = true
        })

        XCTAssertFalse(didResetContext)
        XCTAssertEqual(state.snapshot().sessionID, currentSessionID)
        XCTAssertEqual(state.snapshot().state, .armingTarget)
    }

    func testConcurrentStartRequestsAcceptOnlyOneSession() {
        let state = SynchronizedSessionState()
        let resultLock = NSLock()
        var appliedCount = 0

        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            let disposition = state.handle(
                .startRequested(sessionID: UUID(), mode: .streamingInsert))
            if disposition == .applied {
                resultLock.lock()
                appliedCount += 1
                resultLock.unlock()
            }
        }

        XCTAssertEqual(appliedCount, 1)
    }

    func testSessionBoundHandleRejectsEventsFromPreviousSession() {
        let state = SynchronizedSessionState()
        let previousSessionID = UUID()
        let activeSessionID = UUID()

        XCTAssertEqual(
            state.handle(.startRequested(sessionID: activeSessionID, mode: .streamingInsert)),
            .applied
        )

        XCTAssertEqual(
            state.handle(
                .cancelRequested(sessionID: previousSessionID),
                forSessionID: previousSessionID
            ),
            .ignoredStaleSession
        )
        XCTAssertEqual(state.snapshot().sessionID, activeSessionID)
        XCTAssertEqual(state.snapshot().state, .armingTarget)
    }

    func testAcceptsStartTaskRequiresMatchingArmingSession() {
        let state = SynchronizedSessionState()
        let sessionID = UUID()

        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied
        )
        XCTAssertTrue(state.acceptsStartTask(sessionID: sessionID))
        XCTAssertFalse(state.acceptsStartTask(sessionID: UUID()))

        XCTAssertEqual(state.handle(.cancelRequested(sessionID: sessionID)), .applied)
        XCTAssertFalse(state.acceptsStartTask(sessionID: sessionID))
    }

    func testCommandDecisionsAreReadFromTheOwnedSessionState() {
        let state = SynchronizedSessionState()
        XCTAssertEqual(state.toggleDecision(), .start)
        XCTAssertEqual(state.cancelDecision(), .notRunning)

        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(state.toggleDecision(), .cancelStart(sessionID: sessionID))
        XCTAssertEqual(state.cancelDecision(), .cancel(sessionID: sessionID))
        XCTAssertEqual(
            state.finishBeforeTerminationDecision(),
            .cancelStartingSession(sessionID: sessionID))
        XCTAssertEqual(
            state.saveBeforeTerminationDecision(),
            .cancelActiveSession(sessionID: sessionID))

        XCTAssertEqual(
            state.handle(.recordingStarted(sessionID: sessionID)),
            .applied)
        XCTAssertEqual(state.toggleDecision(), .stop(sessionID: sessionID))
        XCTAssertEqual(state.cancelDecision(), .cancel(sessionID: sessionID))
        XCTAssertEqual(
            state.finishBeforeTerminationDecision(),
            .stopActiveSession(sessionID: sessionID))
        XCTAssertEqual(
            state.saveBeforeTerminationDecision(),
            .cancelActiveSession(sessionID: sessionID))
    }

    func testAbortAdmissionIsOwnedByOneMatchingSessionUntilReleased() throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)

        let admission = state.reserveAbort(
            sessionID: sessionID,
            condition: .abortableSession)

        XCTAssertEqual(admission?.sessionID, sessionID)
        XCTAssertTrue(state.hasAbortAdmission)
        let token = try XCTUnwrap(admission)
        XCTAssertTrue(state.abortAdmissionIsCurrent(token))
        XCTAssertNil(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))
        XCTAssertNil(state.reserveAbort(sessionID: UUID(), condition: .currentSession))

        XCTAssertTrue(state.releaseAbortAdmission(token))
        XCTAssertFalse(state.hasAbortAdmission)
    }

    func testStopAdmissionIsRejectedWhileAbortOwnsTheSession() throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(state.handle(.recordingStarted(sessionID: sessionID)), .applied)
        let admission = try XCTUnwrap(
            state.reserveAbort(sessionID: sessionID, condition: .abortableSession))

        XCTAssertEqual(state.requestStop(sessionID: sessionID), .ignoredInvalidTransition)
        XCTAssertEqual(state.snapshot().state, .recording)

        XCTAssertTrue(state.releaseAbortAdmission(admission))
        XCTAssertEqual(state.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(state.snapshot().state, .finalizing)
        XCTAssertNil(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))
    }

    func testAbortAdmissionConditionDistinguishesCurrentFromAbortableSession() throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert)),
            .applied)
        XCTAssertEqual(state.handle(.recordingStarted(sessionID: sessionID)), .applied)
        XCTAssertEqual(state.handle(.stopRequested(sessionID: sessionID)), .applied)
        XCTAssertEqual(state.handle(.finalSegment(sessionID: sessionID, text: "done")), .applied)
        XCTAssertEqual(state.snapshot().state, .inserting)
        XCTAssertNil(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))
        XCTAssertEqual(
            state.handle(.insertSucceeded(sessionID: sessionID, operationID: UUID())),
            .applied)

        XCTAssertNil(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))
        let admission = try XCTUnwrap(
            state.reserveAbort(sessionID: sessionID, condition: .currentSession))
        XCTAssertFalse(state.abortAdmissionIsCurrent(admission))
        XCTAssertTrue(state.releaseAbortAdmission(admission))
    }

    func testStopFailureRecoveryBlocksLateExternalAbortAndTransfersToStopAbort() throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(state.handle(.recordingStarted(sessionID: sessionID)), .applied)
        XCTAssertEqual(state.requestStop(sessionID: sessionID), .applied)

        XCTAssertEqual(
            state.beginStopFailureRecovery(sessionID: sessionID, reason: "finalize failed"),
            .applied)
        XCTAssertEqual(state.snapshot().state, .error(recoverable: true, message: "finalize failed"))
        XCTAssertNil(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))

        let stopAbort = try XCTUnwrap(
            state.reserveAbort(sessionID: sessionID, condition: .currentSession))
        XCTAssertTrue(state.abortAdmissionIsCurrent(stopAbort))
        XCTAssertNil(state.reserveAbort(sessionID: sessionID, condition: .abortableSession))
        XCTAssertTrue(state.releaseAbortAdmission(stopAbort))
    }

    func testResetDoesNotReleaseAbortReservationAndOldTokenCannotClearNextAdmission() throws {
        let state = SynchronizedSessionState()
        let firstSessionID = UUID()
        let secondSessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: firstSessionID, mode: .streamingInsert)),
            .applied)
        let firstAdmission = try XCTUnwrap(
            state.reserveAbort(sessionID: firstSessionID, condition: .currentSession))

        state.reset()

        XCTAssertNil(state.snapshot().sessionID)
        XCTAssertTrue(state.hasAbortAdmission)
        XCTAssertFalse(state.abortAdmissionIsCurrent(firstAdmission))
        XCTAssertTrue(state.releaseAbortAdmission(firstAdmission))
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: secondSessionID, mode: .streamingInsert)),
            .applied)
        let secondAdmission = try XCTUnwrap(
            state.reserveAbort(sessionID: secondSessionID, condition: .abortableSession))

        XCTAssertFalse(state.releaseAbortAdmission(firstAdmission))
        XCTAssertTrue(state.abortAdmissionIsCurrent(secondAdmission))
        XCTAssertTrue(state.releaseAbortAdmission(secondAdmission))
    }

    func testConcurrentAbortReservationsAcceptOnlyOneToken() throws {
        let state = SynchronizedSessionState()
        let sessionID = UUID()
        XCTAssertEqual(
            state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        let resultLock = NSLock()
        var admissions: [SessionAbortAdmissionToken] = []

        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            guard let admission = state.reserveAbort(
                sessionID: sessionID,
                condition: .abortableSession) else { return }
            resultLock.lock()
            admissions.append(admission)
            resultLock.unlock()
        }

        XCTAssertEqual(admissions.count, 1)
        let admission = try XCTUnwrap(admissions.first)
        XCTAssertTrue(state.releaseAbortAdmission(admission))
    }
}
