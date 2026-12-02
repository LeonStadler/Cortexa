import XCTest
@testable import AppShellSupport

final class VoiceSelectionRevisionTrackerTests: XCTestCase {
    func testUnchangedValuesKeepTheCurrentRevision() {
        var tracker = VoiceSelectionRevisionTracker()

        tracker.recordChange(from: "provider", to: "provider")
        tracker.recordChange(from: 4, to: 4)

        XCTAssertEqual(tracker.current, 0)
        XCTAssertTrue(tracker.isCurrent(0))
    }

    func testEveryChangedSelectionValueInvalidatesThePreviousRevision() {
        var tracker = VoiceSelectionRevisionTracker()
        let initialRevision = tracker.current

        tracker.recordChange(from: "de", to: "en")
        XCTAssertFalse(tracker.isCurrent(initialRevision))
        let languageRevision = tracker.current

        tracker.recordChange(from: "provider-a", to: "provider-b")
        XCTAssertFalse(tracker.isCurrent(languageRevision))
        let providerRevision = tracker.current

        tracker.recordChange(from: "model-a", to: "model-b")
        XCTAssertFalse(tracker.isCurrent(providerRevision))
        let modelRevision = tracker.current

        tracker.recordChange(from: ["override-a"], to: ["override-b"])
        XCTAssertFalse(tracker.isCurrent(modelRevision))
        XCTAssertTrue(tracker.isCurrent(tracker.current))
    }
}
