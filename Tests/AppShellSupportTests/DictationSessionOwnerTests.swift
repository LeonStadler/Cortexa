import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationSessionOwnerTests: XCTestCase {
    func testSessionOwnerAppliesStartAndRecordingTransitionsForCurrentSession() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()

        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.snapshot().state, .recording)
    }

    func testSessionOwnerIgnoresRecordingTransitionFromStaleSession() {
        let owner = DictationSessionOwner()
        let currentSessionID = UUID()

        XCTAssertEqual(owner.requestStart(sessionID: currentSessionID, mode: .finalizeInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: UUID()), .ignoredStaleSession)
        XCTAssertEqual(owner.snapshot().state, .armingTarget)
    }

    func testSessionOwnerAppliesStableCommitOnlyToCurrentSession() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.handle(.audioChunk(sessionID: sessionID)), .applied)

        XCTAssertEqual(
            owner.commitStableTranscript(sessionID: sessionID, committedPrefix: "hello", tail: " world"),
            .applied)
        XCTAssertEqual(
            owner.commitStableTranscript(sessionID: UUID(), committedPrefix: "stale", tail: ""),
            .ignoredStaleSession)
    }

    func testSessionOwnerRecordsAndInterruptsAudioOnlyForCurrentSession() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)

        XCTAssertEqual(owner.recordAudioChunk(sessionID: UUID()), .ignoredStaleSession)
        XCTAssertEqual(owner.recordAudioChunk(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.interruptAudio(sessionID: UUID(), reason: "stale"), .ignoredStaleSession)
        XCTAssertEqual(owner.interruptAudio(sessionID: sessionID, reason: "route changed"), .applied)
        XCTAssertEqual(owner.snapshot().state, .error(recoverable: true, message: "Audio interruption: route changed"))
    }

    func testSessionOwnerResolvesModeAndRecordsDeliveryForCurrentSession() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()

        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.resolveMode(sessionID: UUID(), mode: .finalizeInsert), .ignoredStaleSession)
        XCTAssertEqual(owner.resolveMode(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.recordAudioChunk(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.handle(.finalSegment(sessionID: sessionID, text: "done")), .applied)

        let operationID = UUID()
        XCTAssertEqual(owner.failDelivery(sessionID: UUID(), operationID: operationID, reason: "stale"), .ignoredStaleSession)
        XCTAssertEqual(owner.completeDelivery(sessionID: sessionID, operationID: operationID), .applied)
        XCTAssertEqual(owner.snapshot().state, .completed)
    }

    func testSessionOwnerSetsTargetAvailabilityOnlyForCurrentArmingSession() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        let bindingID = UUID()

        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.setTargetAvailability(sessionID: UUID(), bindingID: bindingID), .ignoredStaleSession)
        XCTAssertEqual(owner.setTargetAvailability(sessionID: sessionID, bindingID: bindingID), .applied)
        XCTAssertEqual(owner.snapshot().targetBindingID, bindingID)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.setTargetAvailability(sessionID: sessionID, bindingID: nil), .ignoredInvalidTransition)
        XCTAssertEqual(owner.snapshot().targetBindingID, bindingID)
    }

    func testSessionOwnerRecordsSessionBoundPartialAndFinalTranscripts() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()

        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.recordAudioChunk(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.recordPartialTranscript(sessionID: UUID(), text: "stale"), .ignoredStaleSession)
        XCTAssertEqual(owner.recordPartialTranscript(sessionID: sessionID, text: "partial"), .applied)
        XCTAssertEqual(owner.snapshot().uncommittedTail, "partial")
        XCTAssertEqual(owner.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.recordFinalTranscript(sessionID: UUID(), text: "stale"), .ignoredStaleSession)
        XCTAssertEqual(owner.recordFinalTranscript(sessionID: sessionID, text: "final"), .applied)
        XCTAssertEqual(owner.snapshot().state, .inserting)
        XCTAssertEqual(owner.snapshot().uncommittedTail, "final")
    }

    func testStopTransitionIsSessionBoundAndRejectsDuplicateStop() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)

        XCTAssertEqual(owner.requestStop(sessionID: UUID()), .ignoredStaleSession)
        XCTAssertEqual(owner.requestStop(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.requestStop(sessionID: sessionID), .ignoredInvalidTransition)
        XCTAssertEqual(owner.snapshot().state, .finalizing)
    }

    func testCancellationTransitionIsSessionBoundAndRejectsDuplicateCancellation() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .finalizeInsert), .applied)

        XCTAssertEqual(owner.requestCancellation(sessionID: UUID()), .ignoredStaleSession)
        XCTAssertEqual(owner.requestCancellation(sessionID: sessionID), .applied)
        XCTAssertEqual(owner.requestCancellation(sessionID: sessionID), .ignoredInvalidTransition)
        XCTAssertEqual(owner.snapshot().state, .cancelled)
    }

    func testFailureTransitionIsSessionBoundAndRejectsDuplicateFailure() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        XCTAssertEqual(owner.requestStart(sessionID: sessionID, mode: .streamingInsert), .applied)
        XCTAssertEqual(owner.markRecordingStarted(sessionID: sessionID), .applied)

        XCTAssertEqual(owner.fail(sessionID: UUID(), reason: "stale"), .ignoredStaleSession)
        XCTAssertEqual(owner.fail(sessionID: sessionID, reason: "audio failed"), .applied)
        XCTAssertEqual(
            owner.fail(sessionID: sessionID, reason: "duplicate failure"),
            .ignoredInvalidTransition)
        XCTAssertEqual(owner.snapshot().state, .error(recoverable: true, message: "audio failed"))
    }
}
