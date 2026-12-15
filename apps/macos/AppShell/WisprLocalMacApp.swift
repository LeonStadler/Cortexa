import AppKit
import SwiftUI

/// Smoke-/Automatisierungspfad: Einstellungen ohne System-Events-Tastatur öffnen (kein Bedienungshilfen-Zugriff für Terminal nötig).
private enum WisprSmokeLaunch {
    static var shouldOpenSettingsAfterLaunch: Bool {
        return ProcessInfo.processInfo.arguments.contains("--wispr-smoke-open-settings")
    }
}

/// Erste sichtbare Oberfläche für Release-/DMG-Starts, damit eine reine Menüleisten-App nicht wie ein No-op wirkt.
private enum FirstVisibleLaunch {
    private static let didPresentKey = "cortexa.launch.didPresentInitialWindow"

    static func shouldPresent(using defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: didPresentKey)
    }

    static func markPresented(using defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: didPresentKey)
    }
}

/// Beendet frische Starts, wenn bereits eine Instanz mit derselben Bundle-ID läuft (z. B. direkter Binary-Start + `open`/AppleScript).
private enum SingleInstanceGuard {
    static func exitIfAnotherInstanceIsRunning() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let otherInstances = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        )
        .filter { $0.processIdentifier != currentPID }
        guard let existing = otherInstances.first else { return }
        existing.activate()
        exit(0)
    }
}

/// Hält den einmaligen `didFinishLaunching`-Observer, ohne `var`-Capture in einer `@Sendable`-Closure.
private final class SmokeOpenSettingsLaunchObserver {
    private var notificationToken: NSObjectProtocol?
    private static var retained: SmokeOpenSettingsLaunchObserver?

    static func start(appState: MacAppState) {
        retained = SmokeOpenSettingsLaunchObserver(appState: appState)
    }

    private init(appState: MacAppState) {
        notificationToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else {
                Self.retained = nil
                return
            }
            if let token = notificationToken {
                NotificationCenter.default.removeObserver(token)
                notificationToken = nil
            }
            Self.retained = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                appState.openSettingsWindow()
            }
        }
    }
}

@MainActor
private final class DictationTerminationDelegate: NSObject, NSApplicationDelegate {
    weak var appState: MacAppState?
    private var terminationAuthorized = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationAuthorized else { return .terminateNow }
        if AppUninstaller.isTerminationHandoffPending {
            return .terminateNow
        }
        guard let appState else { return .terminateNow }
        guard appState.isSessionActive else {
            Task { @MainActor in
                await appState.saveDictationAndPrepareForTermination()
                terminationAuthorized = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }

        let language = AppLanguage(
            rawValue: UserDefaults.standard.string(forKey: "wispr.uiLanguage")
                ?? AppLanguage.system.rawValue
        )?.contentLanguage ?? AppLanguage.resolvedFromSystemPreferences()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = language.text("Diktat läuft noch", "Dictation is still running")
        alert.informativeText = language.text(
            "Wie soll Cortexa mit dem aktuellen Diktat fortfahren?",
            "What should Cortexa do with the current dictation?"
        )
        alert.addButton(withTitle: language.text("Fertigstellen & Beenden", "Finish & Quit"))
        alert.addButton(withTitle: language.text("Sichern & Beenden", "Save & Quit"))
        alert.addButton(withTitle: language.text("Weiterarbeiten", "Keep Working"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { @MainActor in
                await appState.finishDictationAndPrepareForTermination()
                terminationAuthorized = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        case .alertSecondButtonReturn:
            Task { @MainActor in
                await appState.saveDictationAndPrepareForTermination()
                terminationAuthorized = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        default:
            return .terminateCancel
        }
    }
}

@main
struct WisprLocalMacApp: App {
    @NSApplicationDelegateAdaptor(DictationTerminationDelegate.self)
    private var terminationDelegate: DictationTerminationDelegate
    @StateObject private var updaterController: SparkleUpdaterController
    @StateObject private var appState: MacAppState
    private let settingsWindowPresenter: SettingsWindowPresenter
    private let onboardingWindowPresenter: OnboardingWindowPresenter

    init() {
        if AppUninstallHelperMode.runIfRequested(arguments: ProcessInfo.processInfo.arguments) {
            exit(0)
        }
        SingleInstanceGuard.exitIfAnotherInstanceIsRunning()

        let configuration = MacAppConfiguration.load()
        let updaterController = SparkleUpdaterController(configuration: configuration)
        let appState = MacAppState(configuration: configuration)
        let settingsWindowPresenter = SettingsWindowPresenter(appState: appState)
        let onboardingWindowPresenter = OnboardingWindowPresenter(
            appState: appState,
            onboardingStore: appState.onboardingStore
        )
        appState.bindUpdater(updaterController)
        appState.bindOpenSettingsHandler {
            settingsWindowPresenter.show()
        }
        appState.bindMicrophonePermissionCompletionHandler {
            onboardingWindowPresenter.showIfNeeded()
        }
        _updaterController = StateObject(wrappedValue: updaterController)
        _appState = StateObject(wrappedValue: appState)
        self.settingsWindowPresenter = settingsWindowPresenter
        self.onboardingWindowPresenter = onboardingWindowPresenter
        terminationDelegate.appState = appState
        BundleSigningDiagnostics.logStartupIdentityIfDebug()

        if WisprSmokeLaunch.shouldOpenSettingsAfterLaunch {
            SmokeOpenSettingsLaunchObserver.start(appState: appState)
        } else {
            DispatchQueue.main.async {
                if appState.isOnboardingComplete {
                    guard FirstVisibleLaunch.shouldPresent() else { return }
                    FirstVisibleLaunch.markPresented()
                    appState.selectedSettingsTab = .general
                    settingsWindowPresenter.show()
                } else {
                    onboardingWindowPresenter.showIfNeeded()
                }
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(appState)
                .environmentObject(updaterController)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.menuBarIconName)
                    .symbolRenderingMode(.monochrome)
                    .imageScale(.medium)
                    .foregroundStyle(.primary)
                if !appState.menuBarTitle.isEmpty {
                    Text(appState.menuBarTitle)
                        .lineLimit(1)
                }
            }
        }
    }
}
