import AppKit
import ASRCore
import Foundation
import Security
import ServiceManagement
import Darwin

struct AppUninstallPaths {
    let appSupportDirectory: URL
    let appCacheDirectory: URL
    let nemoModelsDirectory: URL
    let nativeModelsDirectory: URL
    let managedNemoRuntimeDirectory: URL
    let temporaryDirectory: URL
    let appBundleURL: URL
    let bundleIdentifier: String

    static func current(
        fileManager: FileManager,
        appBundleURL: URL,
        bundleIdentifier: String
    ) throws -> AppUninstallPaths {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        let caches = try fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        let temporaryDirectory = fileManager.temporaryDirectory

        guard appBundleURL.pathExtension == "app",
              Bundle(url: appBundleURL)?.bundleIdentifier == bundleIdentifier
        else {
            throw AppUninstallerError.invalidAppBundle(appBundleURL)
        }

        return AppUninstallPaths(
            appSupportDirectory: AppShellStoragePaths.appSupportDirectory(
                fileManager: fileManager
            ),
            appCacheDirectory: caches.appendingPathComponent("WisprLocal", isDirectory: true),
            nemoModelsDirectory: caches
                .appendingPathComponent("NeMoSpeech", isDirectory: true)
                .appendingPathComponent("models", isDirectory: true),
            nativeModelsDirectory: applicationSupport
                .appendingPathComponent("Cortexa/NativeVoiceModels", isDirectory: true),
            managedNemoRuntimeDirectory: applicationSupport
                .appendingPathComponent("Cortexa/Runtime/NeMo-Speech", isDirectory: true),
            temporaryDirectory: temporaryDirectory,
            appBundleURL: appBundleURL,
            bundleIdentifier: bundleIdentifier
        )
    }

    init(
        appSupportDirectory: URL,
        appCacheDirectory: URL,
        nemoModelsDirectory: URL,
        nativeModelsDirectory: URL,
        managedNemoRuntimeDirectory: URL,
        temporaryDirectory: URL,
        appBundleURL: URL,
        bundleIdentifier: String
    ) {
        self.appSupportDirectory = appSupportDirectory
        self.appCacheDirectory = appCacheDirectory
        self.nemoModelsDirectory = nemoModelsDirectory
        self.nativeModelsDirectory = nativeModelsDirectory
        self.managedNemoRuntimeDirectory = managedNemoRuntimeDirectory
        self.temporaryDirectory = temporaryDirectory
        self.appBundleURL = appBundleURL
        self.bundleIdentifier = bundleIdentifier
    }
}

struct AppUninstallFailure: Equatable {
    let step: String
    let message: String
}

struct AppUninstallCommandResult: Equatable {
    let terminationStatus: Int32
    let output: String
}

enum AppUninstallCommandRunner {
    static func run(executableURL: URL, arguments: [String]) throws -> AppUninstallCommandResult {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let diagnosticPipe = Pipe()
        process.standardOutput = diagnosticPipe
        process.standardError = diagnosticPipe
        try process.run()
        let outputData = diagnosticPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return AppUninstallCommandResult(
            terminationStatus: process.terminationStatus,
            output: String(data: outputData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
    }
}

enum AppUninstallerError: LocalizedError {
    case invalidAppBundle(URL)
    case missingExecutable
    case activeOperations(String)
    case loginItemCleanupFailed(String)
    case helperLaunchFailed(String)
    case privacyResetFailed(service: String, bundleIdentifier: String, exitCode: Int32, output: String)

    var errorDescription: String? {
        switch self {
        case .invalidAppBundle(let url):
            return "Cortexa konnte das installierte App-Bundle nicht sicher bestimmen: \(url.path)"
        case .activeOperations(let message):
            return message
        case .missingExecutable:
            return "Der Cortexa-App-Executable für den Deinstallationshelfer wurde nicht gefunden."
        case .loginItemCleanupFailed(let reason):
            return "Der automatische Anmeldestart konnte nicht deaktiviert werden: \(reason)"
        case .helperLaunchFailed(let reason):
            return "Der Deinstallationshelfer konnte nicht sicher gestartet werden: \(reason)"
        case .privacyResetFailed(let service, let bundleIdentifier, let exitCode, let output):
            let diagnostic = output.isEmpty ? "tccutil hat keine Diagnoseausgabe geliefert." : output
            return "tccutil konnte \(service) für \(bundleIdentifier) nicht zurücksetzen (Exit-Code \(exitCode)): \(diagnostic)"
        }
    }
}

struct AppUninstallCleanup {
    static let keychainService = "com.wisprlocal.ai.remote-provider"
    static let microphonePrivacyService = "Microphone"
    static let accessibilityPrivacyService = "Accessibility"
    static let temporaryDirectoryPrefixes = [
        "cortexa-voice-model-download-",
        "voice-model-download-",
    ]
    static let parakeetProviderID = "nvidia.parakeet"

    let fileManager: FileManager
    let defaults: UserDefaults
    let removeItem: (URL) throws -> Void
    let deleteKeychainItems: () throws -> Void
    let resetPrivacyService: (String) throws -> Void

    func perform(paths: AppUninstallPaths) -> [AppUninstallFailure] {
        do {
            guard let failures = try VoiceModelInstaller.withExclusiveDownloadWorkspace(
                fileManager: fileManager,
                operation: { performLocked(paths: paths) }
            ) else {
                return [AppUninstallFailure(
                    step: "Modelldownloads",
                    message: "Ein Modelldownload läuft noch in einem anderen Cortexa-Prozess. Bitte beende diesen und versuche die Deinstallation erneut."
                )]
            }
            return failures
        } catch {
            return [AppUninstallFailure(step: "Modelldownloads", message: error.localizedDescription)]
        }
    }

    private func performLocked(paths: AppUninstallPaths) -> [AppUninstallFailure] {
        var failures: [AppUninstallFailure] = []

        attempt("App-Daten", failures: &failures) {
            try removeIfPresent(paths.appSupportDirectory)
        }
        attempt("App-Cache", failures: &failures) {
            try removeIfPresent(paths.appCacheDirectory)
        }
        attempt("NeMo-Modellcache", failures: &failures) {
            try removeKnownParakeetModels(in: paths.nemoModelsDirectory)
        }
        attempt("native Core-ML-Modelle", failures: &failures) {
            try removeIfPresent(paths.nativeModelsDirectory)
        }
        attempt("Cortexa-verwaltete NeMo-Runtime", failures: &failures) {
            try removeManagedNemoRuntimes(in: paths.managedNemoRuntimeDirectory)
        }
        attempt("temporäre Modelldownloads", failures: &failures) {
            try removeTemporaryDownloadDirectories(in: paths.temporaryDirectory)
        }
        attempt("Einstellungen", failures: &failures) {
            defaults.removePersistentDomain(forName: paths.bundleIdentifier)
        }
        attempt("gespeicherte API-Schlüssel", failures: &failures, operation: deleteKeychainItems)
        attempt("Mikrofonfreigabe", failures: &failures) {
            try resetPrivacyService(Self.microphonePrivacyService)
        }
        attempt("Bedienungshilfenfreigabe", failures: &failures) {
            try resetPrivacyService(Self.accessibilityPrivacyService)
        }

        return failures
    }

    private func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try removeItem(url)
    }

    private func removeKnownParakeetModels(in directory: URL) throws {
        let modelFileNames = LocalVoiceModelCatalog.availableModels()
            .filter { $0.providerID == Self.parakeetProviderID }
            .compactMap(\.localFileName)

        for fileName in modelFileNames {
            try removeIfPresent(directory.appendingPathComponent(fileName))
            try removeIfPresent(directory.appendingPathComponent("\(fileName).provenance.json"))
        }

        if fileManager.fileExists(atPath: directory.path) {
            let entries = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for entry in entries where modelFileNames.contains(where: {
                VoiceModelInstaller.isManagedPartialDownload(entry.lastPathComponent, modelFileName: $0)
            }) {
                try removeItem(entry)
            }
        }

        try removeDirectoryIfEmpty(directory)
        try removeDirectoryIfEmpty(directory.deletingLastPathComponent())
    }

    private func removeManagedNemoRuntimes(in directory: URL) throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }

        let entries = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true,
                  isManagedNemoRuntime(entry) || isInterruptedManagedNemoRuntime(entry)
            else { continue }
            try removeItem(entry)
        }

        try removeDirectoryIfEmpty(directory)
        try removeDirectoryIfEmpty(directory.deletingLastPathComponent())
        try removeDirectoryIfEmpty(directory.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func isManagedNemoRuntime(_ directory: URL) -> Bool {
        let manifestURL = directory.appendingPathComponent("cortexa-runtime.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(ManagedNemoRuntimeManifest.self, from: data)
        else {
            return false
        }
        return manifest.managedBy == "Cortexa"
            && manifest.runtimeID == "nemo-speech"
            && manifest.version == directory.lastPathComponent
    }

    private func isInterruptedManagedNemoRuntime(_ directory: URL) -> Bool {
        let components = directory.lastPathComponent.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 5,
              components[0].isEmpty,
              components[1].allSatisfy(\.isNumber),
              components[2].allSatisfy(\.isNumber),
              components[3].allSatisfy(\.isNumber),
              let transaction = components.last,
              let separator = transaction.firstIndex(of: "-"),
              ["installing", "previous"].contains(String(transaction[..<separator]))
        else {
            return false
        }
        return UUID(uuidString: String(transaction[transaction.index(after: separator)...])) != nil
    }

    private func removeTemporaryDownloadDirectories(in directory: URL) throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let entries = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        for entry in entries where Self.temporaryDirectoryPrefixes.contains(where: {
            entry.lastPathComponent.hasPrefix($0)
        }) {
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { continue }
            try removeItem(entry)
        }
    }

    private func removeDirectoryIfEmpty(_ directory: URL) throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let contents = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
        guard contents.isEmpty else { return }
        try removeItem(directory)
    }

    private func attempt(
        _ step: String,
        failures: inout [AppUninstallFailure],
        operation: () throws -> Void
    ) {
        do {
            try operation()
        } catch {
            failures.append(AppUninstallFailure(step: step, message: error.localizedDescription))
        }
    }
}

private struct ManagedNemoRuntimeManifest: Decodable {
    let managedBy: String
    let runtimeID: String
    let version: String
}

/// Each message fits into a single atomic pipe write. A timeout, partial
/// message, closed pipe or missing approval must never start deletion.
enum AppUninstallHandshake: String {
    case ready = "READY\n"
    case cleanup = "CLEANUP\n"

    func send(to output: FileHandle) throws {
        guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw AppUninstallerError.helperLaunchFailed("Die Verbindung zum Helfer ist ungültig.")
        }
        try output.write(contentsOf: Data(rawValue.utf8))
    }

    func receive(from input: FileHandle, timeoutMilliseconds: Int32) throws {
        var descriptor = pollfd(fd: input.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let result = poll(&descriptor, 1, timeoutMilliseconds)
        guard result > 0 else {
            throw AppUninstallerError.helperLaunchFailed(
                result == 0 ? "Zeitüberschreitung beim Verbindungsaufbau." : "Die Verbindung wurde unterbrochen."
            )
        }
        guard let message = try input.read(upToCount: 256), message == Data(rawValue.utf8) else {
            throw AppUninstallerError.helperLaunchFailed("Unerwartete Antwort oder geschlossene Verbindung.")
        }
    }

    func receiveOffMainThread(from input: FileHandle, timeoutMilliseconds: Int32) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try receive(from: input, timeoutMilliseconds: timeoutMilliseconds)
                })
            }
        }
    }
}

@MainActor
enum AppUninstaller {
    nonisolated static let helperArgument = "--cortexa-uninstall-helper"
    private static var requestGate = AppUninstallRequestGate()

    static var isBusy: Bool { requestGate.isReserved }
    static var isTerminationHandoffPending: Bool { requestGate == .released }

    static func begin(prepareForUninstall: @MainActor () async throws -> Void) async throws {
        guard requestGate.reserve() else { return }
        do {
            try await prepareForUninstall()
            try await startUninstallHelper()
        } catch {
            requestGate.reset()
            throw error
        }
        requestGate = .released
        NSApplication.shared.terminate(nil)
    }

    private static func startUninstallHelper() async throws {
        guard let executableURL = Bundle.main.executableURL else {
            throw AppUninstallerError.missingExecutable
        }

        let helper = Process()
        helper.executableURL = executableURL
        helper.arguments = [Self.helperArgument, String(ProcessInfo.processInfo.processIdentifier)]
        let readiness = Pipe()
        let approval = Pipe()
        helper.standardOutput = readiness
        helper.standardInput = approval
        defer {
            approval.fileHandleForWriting.closeFile()
            readiness.fileHandleForReading.closeFile()
        }
        do {
            try helper.run()
            try await AppUninstallHandshake.ready.receiveOffMainThread(
                from: readiness.fileHandleForReading, timeoutMilliseconds: 5_000)
            try Task.checkCancellation()
        } catch {
            if helper.isRunning { helper.terminate() }
            throw error
        }

        let loginStatus = SMAppService.mainApp.status
        do {
            if loginStatus == .enabled || loginStatus == .requiresApproval {
                try await SMAppService.mainApp.unregister()
            }
        } catch {
            throw AppUninstallerError.loginItemCleanupFailed(error.localizedDescription)
        }
        do {
            try Task.checkCancellation()
            try AppUninstallHandshake.cleanup.send(to: approval.fileHandleForWriting)
        } catch {
            var reason = error.localizedDescription
            if loginStatus == .enabled {
                do {
                    try SMAppService.mainApp.register()
                } catch {
                    reason += " Die vorherige Anmeldeoption konnte ebenfalls nicht wiederhergestellt werden: \(error.localizedDescription)"
                }
            }
            throw AppUninstallerError.helperLaunchFailed(reason)
        }
    }
}

enum AppUninstallRequestGate {
    case idle, reserved, released
    init() { self = .idle }
    var isReserved: Bool { self != .idle }

    mutating func reserve() -> Bool {
        guard self == .idle else { return false }
        self = .reserved
        return true
    }

    mutating func reset() {
        if self == .reserved { self = .idle }
    }
}

enum AppUninstallBundleMover {
    enum Result: Equatable {
        case movedToTrash
        case alreadyMissing
    }

    static func moveToTrash(
        bundleURL: URL,
        fileManager: FileManager,
        trashItem: (URL) throws -> Void
    ) throws -> Result {
        guard fileManager.fileExists(atPath: bundleURL.path) else {
            return .alreadyMissing
        }

        do {
            try trashItem(bundleURL)
            return .movedToTrash
        } catch {
            guard !fileManager.fileExists(atPath: bundleURL.path) else {
                throw error
            }
            return .alreadyMissing
        }
    }
}

@MainActor
enum AppUninstallHelperMode {
    static func runIfRequested(arguments: [String]) -> Bool {
        guard let helperIndex = arguments.firstIndex(of: AppUninstaller.helperArgument) else {
            return false
        }
        guard arguments.indices.contains(helperIndex + 1),
              let parentPID = pid_t(arguments[helperIndex + 1]),
              parentPID > 1, parentPID == getppid(), isAuthorizedParent(parentPID)
        else { return true }

        // This is a separate process, before any AppShell services or UI start.
        // An EOF (including a force-quit before approval) is not authorization.
        do {
            try AppUninstallHandshake.ready.send(to: .standardOutput)
            try AppUninstallHandshake.cleanup.receive(from: .standardInput, timeoutMilliseconds: 15_000)
        } catch {
            // The parent owns pre-handoff diagnostics and the only error dialog.
            return true
        }
        guard waitForParentToExit(parentPID, timeout: .seconds(30)) else {
            showResult(
                title: "Deinstallation abgebrochen",
                message: "Cortexa läuft noch. Die App und ihre Daten wurden nicht gelöscht.",
                style: .warning
            )
            return true
        }
        runCleanup()
        return true
    }

    private static func isAuthorizedParent(_ processIdentifier: pid_t) -> Bool {
        guard let parent = NSRunningApplication(processIdentifier: processIdentifier),
              parent.bundleIdentifier == "com.wisprlocal.mac",
              parent.executableURL?.standardizedFileURL == Bundle.main.executableURL?.standardizedFileURL
        else {
            return false
        }
        return true
    }

    private static func runCleanup() {
        let fileManager = FileManager.default
        let bundleURL = Bundle.main.bundleURL
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            showResult(
                title: "Deinstallation fehlgeschlagen",
                message: "Die Bundle-ID der App konnte nicht ermittelt werden.",
                style: .critical
            )
            return
        }

        do {
            let paths = try AppUninstallPaths.current(
                fileManager: fileManager,
                appBundleURL: bundleURL,
                bundleIdentifier: bundleIdentifier
            )
            let cleanup = AppUninstallCleanup(
                fileManager: fileManager,
                defaults: .standard,
                removeItem: { try fileManager.removeItem(at: $0) },
                deleteKeychainItems: deleteRemoteProviderSecrets,
                resetPrivacyService: resetPrivacyService
            )
            let failures = cleanup.perform(paths: paths)
            guard failures.isEmpty else {
                showResult(
                    title: "Deinstallation nicht abgeschlossen",
                    message: failures.map { "\($0.step): \($0.message)" }.joined(separator: "\n")
                        + "\n\nCortexas App-Daten können bereits gelöscht sein. Die App bleibt installiert, damit du die fehlgeschlagenen Schritte erneut versuchen kannst.",
                    style: .warning
                )
                return
            }

            let bundleMove: AppUninstallBundleMover.Result
            do {
                bundleMove = try AppUninstallBundleMover.moveToTrash(
                    bundleURL: paths.appBundleURL,
                    fileManager: fileManager,
                    trashItem: { try fileManager.trashItem(at: $0, resultingItemURL: nil) }
                )
            } catch {
                showResult(
                    title: "Daten gelöscht, App noch installiert",
                    message: "Cortexas Daten wurden gelöscht, aber die App konnte nicht in den Papierkorb verschoben werden: \(error.localizedDescription)\n\nBitte verschiebe Cortexa.app manuell in den Papierkorb.",
                    style: .warning
                )
                return
            }

            switch bundleMove {
            case .movedToTrash:
                showResult(
                    title: "Cortexa wurde deinstalliert",
                    message: "Die App wurde in den Papierkorb verschoben. Leere den Papierkorb, um die App-Datei endgültig zu entfernen.",
                    style: .informational
                )
            case .alreadyMissing:
                showResult(
                    title: "Cortexa wurde bereits deinstalliert",
                    message: "Die App-Datei war bereits aus ihrem ursprünglichen Ordner entfernt. Die Cortexa-Daten und lokalen Modelle wurden ebenfalls gelöscht.",
                    style: .informational
                )
            }
        } catch {
            showResult(
                title: "Deinstallation fehlgeschlagen",
                message: error.localizedDescription,
                style: .critical
            )
        }
    }

    nonisolated static func waitForParentToExit(_ pid: pid_t, timeout: Duration) -> Bool {
        guard pid > 1 else { return false }
        let deadline = ContinuousClock.now + timeout
        while kill(pid, 0) == 0 || errno == EPERM {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return errno == ESRCH
    }

    private static func deleteRemoteProviderSecrets() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppUninstallCleanup.keychainService,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(
                domain: "AppUninstaller.Keychain",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Keychain-Löschung fehlgeschlagen (Status \(status))."]
            )
        }
    }

    private static func resetPrivacyService(_ service: String) throws {
        let result = try AppUninstallCommandRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tccutil"),
            arguments: ["reset", service, "com.wisprlocal.mac"]
        )
        guard result.terminationStatus == 0 else {
            throw AppUninstallerError.privacyResetFailed(
                service: service,
                bundleIdentifier: "com.wisprlocal.mac",
                exitCode: result.terminationStatus,
                output: result.output
            )
        }
    }

    private static func showResult(title: String, message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        alert.addButton(withTitle: "OK")
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.activate()
        alert.runModal()
    }
}
