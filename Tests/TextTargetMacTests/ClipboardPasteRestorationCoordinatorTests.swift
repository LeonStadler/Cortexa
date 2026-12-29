import XCTest
@testable import TextTargetMac

#if os(macOS)
import AppKit

@MainActor
final class ClipboardPasteRestorationCoordinatorTests: XCTestCase {
    func testRestoresPreviousClipboardContentsAfterPasteDelay() throws {
        let pasteboard = makePasteboard()
        let customType = NSPasteboard.PasteboardType("org.cortexa.test-payload")
        let originalItem = NSPasteboardItem()
        originalItem.setString("original", forType: .string)
        originalItem.setData(Data([0xCA, 0xFE]), forType: customType)
        pasteboard.writeObjects([originalItem])
        let coordinator = ClipboardPasteRestorationCoordinator(restorationDelay: 0.02)

        let scheduled = try coordinator.paste(
            "dictation",
            to: pasteboard,
            restorePreviousContents: true,
            sendPaste: {}
        )
        XCTAssertTrue(scheduled)
        XCTAssertEqual(pasteboard.string(forType: .string), "dictation")

        wait(for: 0.05)

        XCTAssertEqual(pasteboard.string(forType: .string), "original")
        XCTAssertEqual(pasteboard.pasteboardItems?.first?.data(forType: customType), Data([0xCA, 0xFE]))
    }

    func testRapidPastesRestoreOnlyAfterLatestPaste() throws {
        let pasteboard = makePasteboard()
        pasteboard.setString("original", forType: .string)
        let coordinator = ClipboardPasteRestorationCoordinator(restorationDelay: 0.04)

        try coordinator.paste("first", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        wait(for: 0.01)
        try coordinator.paste("final", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        wait(for: 0.015)
        XCTAssertEqual(pasteboard.string(forType: .string), "final")

        wait(for: 0.05)
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
    }

    func testExternalClipboardChangeIsNotOverwritten() throws {
        let pasteboard = makePasteboard()
        pasteboard.setString("original", forType: .string)
        let coordinator = ClipboardPasteRestorationCoordinator(restorationDelay: 0.03)

        try coordinator.paste("dictation", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        pasteboard.setString("copied by user", forType: .string)
        wait(for: 0.05)

        XCTAssertEqual(pasteboard.string(forType: .string), "copied by user")
    }

    func testNextPasteCapturesExternalClipboardAsNewBaseline() throws {
        let pasteboard = makePasteboard()
        pasteboard.setString("original", forType: .string)
        let coordinator = ClipboardPasteRestorationCoordinator(restorationDelay: 0.04)

        try coordinator.paste("first", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        pasteboard.setString("copied by user", forType: .string)
        try coordinator.paste("second", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        wait(for: 0.06)

        XCTAssertEqual(pasteboard.string(forType: .string), "copied by user")
    }

    func testDisablingRestorationCancelsPendingRestore() throws {
        let pasteboard = makePasteboard()
        pasteboard.setString("original", forType: .string)
        let coordinator = ClipboardPasteRestorationCoordinator(restorationDelay: 0.03)

        try coordinator.paste("first", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        try coordinator.paste("leave on clipboard", to: pasteboard, restorePreviousContents: false, sendPaste: {})
        wait(for: 0.05)

        XCTAssertEqual(pasteboard.string(forType: .string), "leave on clipboard")
    }

    func testMainQueueRemainsResponsiveDuringRestoreDelay() throws {
        let pasteboard = makePasteboard()
        let coordinator = ClipboardPasteRestorationCoordinator(restorationDelay: 0.08)
        var heartbeatRan = false

        try coordinator.paste("dictation", to: pasteboard, restorePreviousContents: true, sendPaste: {})
        DispatchQueue.main.async { heartbeatRan = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        wait(for: 0.1)
        XCTAssertTrue(heartbeatRan)
    }

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard.withUniqueName()
    }

    private func wait(for interval: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(interval))
    }
}
#endif
