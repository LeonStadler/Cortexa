#if canImport(XCTest)
import XCTest
@testable import AppShellSupport

@MainActor
final class DictationStatusProjectionControllerTests: XCTestCase {
    func testInitialValuesMatchMacAppStateProjectionDefaults() {
        let controller = DictationStatusProjectionController()

        XCTAssertEqual(controller.recordingStatus, .idle)
        XCTAssertEqual(controller.lastTranscript, "")
        XCTAssertFalse(controller.isSessionActive)
    }

    func testRuntimeUpdatesProjectStatusTranscriptAndSessionActivity() {
        let controller = DictationStatusProjectionController()

        controller.updateRecordingStatus(.recording)
        controller.updateLastTranscript("Zwischenstand")
        controller.updateSessionActivity(true)

        XCTAssertEqual(controller.recordingStatus, .recording)
        XCTAssertEqual(controller.lastTranscript, "Zwischenstand")
        XCTAssertTrue(controller.isSessionActive)
    }

    func testUpdatesCanProjectRuntimeResetValues() {
        let controller = DictationStatusProjectionController()
        controller.updateRecordingStatus(.recording)
        controller.updateLastTranscript("Zwischenstand")
        controller.updateSessionActivity(true)

        controller.updateRecordingStatus(.idle)
        controller.updateLastTranscript("")
        controller.updateSessionActivity(false)

        XCTAssertEqual(controller.recordingStatus, .idle)
        XCTAssertEqual(controller.lastTranscript, "")
        XCTAssertFalse(controller.isSessionActive)
    }

    func testDeletingLastHistoryEntryClearsItsCachedFinalTranscript() {
        let controller = DictationStatusProjectionController()
        let jobID = UUID()
        controller.updateFinalTranscript("letztes Diktat", jobID: jobID)

        controller.clearTranscriptIfDeletedHistoryMatches(
            deletedJobIDs: [jobID],
            remainingEntries: []
        )

        XCTAssertEqual(controller.lastTranscript, "")
        XCTAssertNil(controller.lastTranscriptJobID)
    }

    func testDeletingLatestHistoryEntryProjectsRemainingLatestTranscript() {
        let controller = DictationStatusProjectionController()
        let latestJobID = UUID()
        let remainingEntry = TranscriptHistoryEntry(text: "vorheriges Diktat", languageCode: "de", mode: "finalize")
        controller.updateFinalTranscript("aktuelles Diktat", jobID: latestJobID)

        controller.clearTranscriptIfDeletedHistoryMatches(
            deletedJobIDs: [latestJobID],
            remainingEntries: [remainingEntry]
        )

        XCTAssertEqual(controller.lastTranscript, "vorheriges Diktat")
        XCTAssertEqual(controller.lastTranscriptJobID, remainingEntry.id)
    }

    func testDeletingCachedTranscriptDoesNotClearAnActiveSession() {
        let controller = DictationStatusProjectionController()
        let jobID = UUID()
        controller.updateFinalTranscript("aktives Diktat", jobID: jobID)
        controller.updateSessionActivity(true)

        controller.clearTranscriptIfDeletedHistoryMatches(
            deletedJobIDs: [jobID],
            remainingEntries: []
        )

        XCTAssertEqual(controller.lastTranscript, "aktives Diktat")
        XCTAssertTrue(controller.isSessionActive)
    }
}
#endif
