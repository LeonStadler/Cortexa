import AppKit
import Foundation

final class MediaPlaybackService: @unchecked Sendable {
    typealias ApplicationRunningCheck = (String) -> Bool
    typealias AppleScriptRunner = (String, (String) -> Void) -> String?

    private struct Player {
        let applicationName: String
        let bundleIdentifier: String
    }

    private static let players = [
        Player(applicationName: "Music", bundleIdentifier: "com.apple.Music"),
        Player(applicationName: "Spotify", bundleIdentifier: "com.spotify.client"),
    ]

    private let isApplicationRunning: ApplicationRunningCheck
    private let runAppleScript: AppleScriptRunner
    private let lock = NSRecursiveLock()
    private var pausedBundleIdentifiers: Set<String> = []

    init(
        isApplicationRunning: @escaping ApplicationRunningCheck,
        runAppleScript: @escaping AppleScriptRunner
    ) {
        self.isApplicationRunning = isApplicationRunning
        self.runAppleScript = runAppleScript
    }

    static func forCurrentMac() -> MediaPlaybackService {
        MediaPlaybackService(
            isApplicationRunning: { bundleIdentifier in
                !NSRunningApplication.runningApplications(
                    withBundleIdentifier: bundleIdentifier).isEmpty
            },
            runAppleScript: { source, publishDiagnostic in
                guard let script = NSAppleScript(source: source) else { return nil }
                var error: NSDictionary?
                let descriptor = script.executeAndReturnError(&error)
                if let error, let message = error[NSAppleScript.errorMessage] as? String {
                    publishDiagnostic("Media control skipped: \(message)")
                }
                return descriptor.stringValue
            })
    }

    func resetPausedPlayers() {
        lock.lock()
        defer { lock.unlock() }
        pausedBundleIdentifiers.removeAll()
    }

    func pausePlaybackForActivePlayers(publishDiagnostic: @escaping (String) -> Void) {
        lock.lock()
        defer { lock.unlock() }

        for player in Self.players {
            guard isApplicationRunning(player.bundleIdentifier) else { continue }
            let result = runAppleScript(Self.pauseScript(for: player), publishDiagnostic)
            if result == "paused" {
                pausedBundleIdentifiers.insert(player.bundleIdentifier)
            }
        }
    }

    func resumePlaybackPausedByCortexa(publishDiagnostic: @escaping (String) -> Void) {
        lock.lock()
        defer { lock.unlock() }

        for player in Self.players where pausedBundleIdentifiers.contains(player.bundleIdentifier) {
            _ = runAppleScript(Self.playScript(for: player), publishDiagnostic)
        }
        pausedBundleIdentifiers.removeAll()
    }

    private static func pauseScript(for player: Player) -> String {
        """
        tell application "\(player.applicationName)"
            if player state is playing then
                pause
                return "paused"
            end if
            return "noop"
        end tell
        """
    }

    private static func playScript(for player: Player) -> String {
        """
        tell application "\(player.applicationName)"
            play
        end tell
        """
    }
}
