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
