#if canImport(XCTest)
import ASRCore
import Foundation
import XCTest
@testable import AppShellSupport

final class AppUninstallerTests: XCTestCase {
    func testCleanupDoesNotRemoveDataWhileAnotherProcessDownloads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_SH); print('ready',flush=True); sys.stdin.read(1)", root.appendingPathComponent("cortexa-voice-model-workspace.lock").path]
        let input = Pipe()
        let output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        XCTAssertEqual(String(data: output.fileHandleForReading.readData(ofLength: 6), encoding: .utf8), "ready\n")
        let fileManager = UninstallScopedFileManager(root: root)
        let domain = "AppUninstallerLease.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defaults.set("preserved", forKey: "preference")
        defer { defaults.removePersistentDomain(forName: domain) }
        var touched = false
        let cleanup = AppUninstallCleanup(fileManager: fileManager, defaults: defaults,
            removeItem: { _ in touched = true }, deleteKeychainItems: { touched = true },
            resetPrivacyService: { _ in touched = true })
        let paths = makePaths(root: root, appSupportDirectory: support,
            appCacheDirectory: root.appendingPathComponent("cache"),
            nemoModelsDirectory: root.appendingPathComponent("models"),
            nativeModelsDirectory: root.appendingPathComponent("native"),
            managedNemoRuntimeDirectory: root.appendingPathComponent("runtime"),
            temporaryDirectory: root, preferencesDomain: domain)
        let failures = cleanup.perform(paths: paths)
        XCTAssertEqual(failures.first?.step, "Modelldownloads")
        XCTAssertFalse(touched)
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.path))
        XCTAssertEqual(defaults.string(forKey: "preference"), "preserved")
        try input.fileHandleForWriting.write(contentsOf: Data("x".utf8))
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
    }
    func testUninstallRequestGateIgnoresDuplicateStartsAndCanRetryAfterFailure() {
        var gate = AppUninstallRequestGate()

        XCTAssertFalse(gate.isReserved)
        XCTAssertTrue(gate.reserve())
        XCTAssertTrue(gate.isReserved)
        XCTAssertFalse(gate.reserve())
        gate.reset()
        XCTAssertFalse(gate.isReserved)
        XCTAssertTrue(gate.reserve())
    }

    func testBundleAlreadyMovedToTrashIsTreatedAsCompleted() throws {
        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("Cortexa.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundleURL.deletingLastPathComponent()) }

        let result = try AppUninstallBundleMover.moveToTrash(
            bundleURL: bundleURL,
            fileManager: .default,
            trashItem: { url in
                try FileManager.default.removeItem(at: url)
                throw CocoaError(.fileNoSuchFile)
            }
        )

        XCTAssertEqual(result, .alreadyMissing)
    }

    func testMissingBundleDoesNotAttemptToMoveItAgain() throws {
        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("Cortexa.app", isDirectory: true)
        var attemptedMove = false

        let result = try AppUninstallBundleMover.moveToTrash(
            bundleURL: bundleURL,
            fileManager: .default,
            trashItem: { _ in attemptedMove = true }
        )

        XCTAssertEqual(result, .alreadyMissing)
        XCTAssertFalse(attemptedMove)
    }

    func testCommandRunnerCapturesStandardOutputAndErrorOnFailure() throws {
        let result = try AppUninstallCommandRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'stdout diagnostic'; printf 'stderr diagnostic' >&2; exit 17"]
        )

        XCTAssertEqual(result.terminationStatus, 17)
        XCTAssertTrue(result.output.contains("stdout diagnostic"))
        XCTAssertTrue(result.output.contains("stderr diagnostic"))
    }

    func testPrivacyResetFailureIncludesExitCodeAndFallbackDiagnostic() {
        let error = AppUninstallerError.privacyResetFailed(
            service: "Microphone",
            bundleIdentifier: "com.wisprlocal.mac",
            exitCode: 70,
            output: ""
        )

        XCTAssertEqual(
            error.errorDescription,
            "tccutil konnte Microphone für com.wisprlocal.mac nicht zurücksetzen (Exit-Code 70): tccutil hat keine Diagnoseausgabe geliefert."
        )
    }

    func testCleanupRemovesOnlyCortexaManagedModelAndRuntimeFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let support = root.appendingPathComponent("Application Support/WisprLocal", isDirectory: true)
        let appCache = root.appendingPathComponent("Caches/WisprLocal", isDirectory: true)
        let modelCache = root.appendingPathComponent("Caches/NeMoSpeech/models", isDirectory: true)
        let runtimeRoot = root.appendingPathComponent(
            "Application Support/Cortexa/Runtime/NeMo-Speech", isDirectory: true
        )
        let nativeModels = root.appendingPathComponent(
            "Application Support/Cortexa/NativeVoiceModels", isDirectory: true
        )
        let temporary = root.appendingPathComponent("Temporary", isDirectory: true)
        let unmanagedRuntime = root.appendingPathComponent("External/nemo-speech", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modelCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unmanagedRuntime, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nativeModels, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let transcript = support.appendingPathComponent("transcript-history.json")
        let whisperModelsDirectory = support
            .appendingPathComponent("runtime", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: whisperModelsDirectory, withIntermediateDirectories: true)
        let whisperModelURLs = LocalVoiceModelCatalog.availableModels()
            .filter { $0.providerID == VoiceProviderID.whisperCpp.rawValue }
            .compactMap(\.localFileName)
            .map { whisperModelsDirectory.appendingPathComponent($0) }
        for modelURL in whisperModelURLs {
            try Data("model".utf8).write(to: modelURL)
        }
        let appDebugLog = appCache.appendingPathComponent("debug.log")
        let parakeetModel = modelCache.appendingPathComponent("parakeet-tdt-0.6b-v3.q8_0.gguf")
        let parakeetProvenance = modelCache.appendingPathComponent(
            "parakeet-tdt-0.6b-v3.q8_0.gguf.provenance.json")
        let unrelatedModel = modelCache.appendingPathComponent("other-model.gguf")
        let partialDownload = modelCache.appendingPathComponent(
            ".cortexa-model-download-parakeet-tdt-0.6b-v3.q8_0.gguf.partial"
        )
        let uniquePartial = modelCache.appendingPathComponent(
            ".cortexa-model-download-parakeet-tdt-0.6b-v3.q8_0.gguf.\(UUID().uuidString).partial")
        let unrelatedPartial = modelCache.appendingPathComponent(
            ".cortexa-model-download-parakeet-tdt-0.6b-v3.q8_0.gguf.not-a-uuid.partial")
        let cortexaTemporary = temporary.appendingPathComponent(
            "cortexa-voice-model-download-interrupted", isDirectory: true
        )
        let unrelatedTemporary = temporary.appendingPathComponent("another-app", isDirectory: true)
        try Data("history".utf8).write(to: transcript)
        try Data("log".utf8).write(to: appDebugLog)
        try Data("model".utf8).write(to: parakeetModel)
        try Data("{}".utf8).write(to: parakeetProvenance)
        try Data("other".utf8).write(to: unrelatedModel)
        try Data("partial".utf8).write(to: partialDownload)
        try Data("partial".utf8).write(to: uniquePartial)
        try Data("keep".utf8).write(to: unrelatedPartial)
        try FileManager.default.createDirectory(at: cortexaTemporary, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelatedTemporary, withIntermediateDirectories: true)

        let managedRuntime = runtimeRoot.appendingPathComponent("0.1.0", isDirectory: true)
        try FileManager.default.createDirectory(at: managedRuntime, withIntermediateDirectories: true)
        let manifest = """
        {"managedBy":"Cortexa","runtimeID":"nemo-speech","version":"0.1.0"}
        """
        try Data(manifest.utf8).write(
            to: managedRuntime.appendingPathComponent("cortexa-runtime.json")
        )
        let interruptedRuntime = runtimeRoot.appendingPathComponent(
            ".0.1.0.installing-12345678-1234-1234-1234-123456789abc", isDirectory: true
        )
        try FileManager.default.createDirectory(at: interruptedRuntime, withIntermediateDirectories: true)
        try Data("partial runtime".utf8).write(
            to: interruptedRuntime.appendingPathComponent("nemo-speech")
        )
        let unrelatedRuntime = runtimeRoot.appendingPathComponent(
            ".local.installing-12345678-1234-1234-1234-123456789abc", isDirectory: true
        )
        try FileManager.default.createDirectory(at: unrelatedRuntime, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: unrelatedRuntime.appendingPathComponent("keep.txt"))
        let externalMarker = unmanagedRuntime.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: externalMarker)
        try Data("model bundle".utf8).write(to: nativeModels.appendingPathComponent("phonon-model"))

        let preferencesDomain = "AppUninstallerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: preferencesDomain))
        defaults.set("saved", forKey: "preference")
        var deletedKeychain = false
        var resetServices: [String] = []
        let cleanup = AppUninstallCleanup(
            fileManager: .default,
            defaults: defaults,
            removeItem: { try FileManager.default.removeItem(at: $0) },
            deleteKeychainItems: { deletedKeychain = true },
            resetPrivacyService: { resetServices.append($0) }
        )
        let paths = makePaths(
            root: root,
            appSupportDirectory: support,
            appCacheDirectory: appCache,
            nemoModelsDirectory: modelCache,
            nativeModelsDirectory: nativeModels,
            managedNemoRuntimeDirectory: runtimeRoot,
            temporaryDirectory: temporary,
            preferencesDomain: preferencesDomain
        )

        let failures = cleanup.perform(paths: paths)

        XCTAssertTrue(failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
        XCTAssertFalse(whisperModelURLs.contains { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: appCache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parakeetModel.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parakeetProvenance.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialDownload.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: uniquePartial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedPartial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nativeModels.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedRuntime.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: interruptedRuntime.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cortexaTemporary.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedRuntime.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedModel.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedTemporary.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalMarker.path))
        XCTAssertNil(defaults.string(forKey: "preference"))
        XCTAssertTrue(deletedKeychain)
        XCTAssertEqual(
            resetServices,
            [AppUninstallCleanup.microphonePrivacyService, AppUninstallCleanup.accessibilityPrivacyService]
        )
    }

    func testCleanupReportsFailuresAndContinuesOtherSteps() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let support = root.appendingPathComponent("Application Support/WisprLocal", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var resetServices: [String] = []
        let preferencesDomain = "AppUninstallerFailures.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: preferencesDomain))
        let cleanup = AppUninstallCleanup(
            fileManager: .default,
            defaults: defaults,
            removeItem: { url in
                if url == support {
                    throw TestUninstallFailure.fileAccess
                }
                try FileManager.default.removeItem(at: url)
            },
            deleteKeychainItems: { throw TestUninstallFailure.keychain },
            resetPrivacyService: { service in
                resetServices.append(service)
                if service == AppUninstallCleanup.accessibilityPrivacyService {
                    throw TestUninstallFailure.privacy
                }
            }
        )
        let paths = makePaths(
            root: root,
            appSupportDirectory: support,
            appCacheDirectory: root.appendingPathComponent("missing-cache", isDirectory: true),
            nemoModelsDirectory: root.appendingPathComponent("missing-models", isDirectory: true),
            nativeModelsDirectory: root.appendingPathComponent("missing-native-models", isDirectory: true),
            managedNemoRuntimeDirectory: root.appendingPathComponent("missing-runtime", isDirectory: true),
            temporaryDirectory: root.appendingPathComponent("missing-temp", isDirectory: true),
            preferencesDomain: preferencesDomain
        )

        let failures = cleanup.perform(paths: paths)

        XCTAssertTrue(FileManager.default.fileExists(atPath: support.path))
        XCTAssertEqual(
            failures.map(\.step),
            ["App-Daten", "gespeicherte API-Schlüssel", "Bedienungshilfenfreigabe"]
        )
        XCTAssertEqual(resetServices, ["Microphone", "Accessibility"])
    }

    private func makePaths(
        root: URL,
        appSupportDirectory: URL,
        appCacheDirectory: URL,
        nemoModelsDirectory: URL,
        nativeModelsDirectory: URL,
        managedNemoRuntimeDirectory: URL,
        temporaryDirectory: URL,
        preferencesDomain: String
    ) -> AppUninstallPaths {
        AppUninstallPaths(
            appSupportDirectory: appSupportDirectory,
            appCacheDirectory: appCacheDirectory,
            nemoModelsDirectory: nemoModelsDirectory,
            nativeModelsDirectory: nativeModelsDirectory,
            managedNemoRuntimeDirectory: managedNemoRuntimeDirectory,
            temporaryDirectory: temporaryDirectory,
            appBundleURL: root.appendingPathComponent("Cortexa.app", isDirectory: true),
            bundleIdentifier: preferencesDomain
        )
    }
}

private final class UninstallScopedFileManager: FileManager, @unchecked Sendable {
    private let root: URL
    init(root: URL) { self.root = root; super.init() }
    override var temporaryDirectory: URL { root }
}

private enum TestUninstallFailure: Error {
    case fileAccess
    case keychain
    case privacy
}
#endif
