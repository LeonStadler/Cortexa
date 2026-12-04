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
}
