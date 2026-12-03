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
}
#endif
