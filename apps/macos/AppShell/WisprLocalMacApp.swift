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

@MainActor
private final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var appState: MacAppState?
    var presentInitialWindow: (() -> Void)?
    private var terminationPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        presentInitialWindow?()
        presentInitialWindow = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppUninstaller.isTerminationHandoffPending { return .terminateNow }
        guard !AppUninstaller.isBusy else { return .terminateCancel }
        guard !terminationPending else { return .terminateLater }
        guard let appState else { return .terminateNow }

        terminationPending = true
        let decision = appState.isSessionActive ? askHowToFinish() : .save
        guard decision != .keepWorking else {
            terminationPending = false
            return .terminateCancel
        }
        Task { @MainActor in
            if decision == .finish {
                await appState.finishDictationAndPrepareForTermination()
            } else {
                await appState.saveDictationAndPrepareForTermination()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private enum QuitDecision { case finish, save, keepWorking }

    private func askHowToFinish() -> QuitDecision {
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
        case .alertFirstButtonReturn: return .finish
        case .alertSecondButtonReturn: return .save
        default: return .keepWorking
        }
    }
}

@main
struct WisprLocalMacApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self)
    private var lifecycleDelegate: AppLifecycleDelegate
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
        appState.bindOpenSettingsHandler { [weak settingsWindowPresenter] in
            settingsWindowPresenter?.show()
        }
        _updaterController = StateObject(wrappedValue: updaterController)
        _appState = StateObject(wrappedValue: appState)
        self.settingsWindowPresenter = settingsWindowPresenter
        self.onboardingWindowPresenter = onboardingWindowPresenter
        lifecycleDelegate.appState = appState

        lifecycleDelegate.presentInitialWindow = {
            if WisprSmokeLaunch.shouldOpenSettingsAfterLaunch {
                appState.openSettingsWindow()
            } else if appState.isOnboardingComplete {
                guard FirstVisibleLaunch.shouldPresent() else { return }
                FirstVisibleLaunch.markPresented()
                appState.selectedSettingsTab = .general
                settingsWindowPresenter.show()
            } else {
                onboardingWindowPresenter.showIfNeeded()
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
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button((AppLanguage(rawValue: UserDefaults.standard.string(forKey: "wispr.uiLanguage")
                    ?? AppLanguage.system.rawValue) ?? .system).contentLanguage.text("Cortexa beenden", "Quit Cortexa")) {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: [.command])
            }
        }
    }
}
