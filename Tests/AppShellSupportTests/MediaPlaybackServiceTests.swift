import AppKit
import Foundation
import XCTest
@testable import AppShellSupport

final class MediaPlaybackServiceTests: XCTestCase {
    func testPauseAndResumeOnlyPlayersPausedByCortexa() {
        var scripts: [String] = []
        var responses = ["paused", "noop", "played"]
        let service = MediaPlaybackService(
            isApplicationRunning: { _ in true },
            runAppleScript: { source, _ in
                scripts.append(source)
                return responses.removeFirst()
            })

        service.pausePlaybackForActivePlayers(publishDiagnostic: { _ in })
        service.resumePlaybackPausedByCortexa(publishDiagnostic: { _ in })
        service.resumePlaybackPausedByCortexa(publishDiagnostic: { _ in })

        XCTAssertEqual(scripts.count, 3)
        XCTAssertTrue(scripts[0].contains("tell application \"Music\""))
        XCTAssertTrue(scripts[0].contains("if player state is playing then"))
        XCTAssertTrue(scripts[1].contains("tell application \"Spotify\""))
        XCTAssertTrue(scripts[2].contains("tell application \"Music\""))
        XCTAssertTrue(scripts[2].contains("play"))
    }

    func testNonRunningPlayersAreNotQueriedByAppleScript() {
        var scripts: [String] = []
        let service = MediaPlaybackService(
            isApplicationRunning: { _ in false },
            runAppleScript: { source, _ in
                scripts.append(source)
                return "paused"
            })

        service.pausePlaybackForActivePlayers(publishDiagnostic: { _ in })
        service.resumePlaybackPausedByCortexa(publishDiagnostic: { _ in })

        XCTAssertTrue(scripts.isEmpty)
    }

    func testFailedPauseDoesNotCausePlaybackToResume() {
        var scripts: [String] = []
        let service = MediaPlaybackService(
            isApplicationRunning: { $0 == "com.apple.Music" },
            runAppleScript: { source, _ in
                scripts.append(source)
                return nil
            })

        service.pausePlaybackForActivePlayers(publishDiagnostic: { _ in })
        service.resumePlaybackPausedByCortexa(publishDiagnostic: { _ in })

        XCTAssertEqual(scripts.count, 1)
        XCTAssertTrue(scripts[0].contains("tell application \"Music\""))
    }

    func testResetForgetsPriorPauseOwnership() {
        var scripts: [String] = []
        let service = MediaPlaybackService(
            isApplicationRunning: { $0 == "com.apple.Music" },
            runAppleScript: { source, _ in
                scripts.append(source)
                return "paused"
            })

        service.pausePlaybackForActivePlayers(publishDiagnostic: { _ in })
        service.resetPausedPlayers()
        service.resumePlaybackPausedByCortexa(publishDiagnostic: { _ in })

        XCTAssertEqual(scripts.count, 1)
    }
}
