#if canImport(XCTest)
import Foundation
import XCTest
@testable import ASRCore

final class VoiceModelDownloadWorkspaceTests: XCTestCase {
    #if os(macOS)
    func testTargetLeaseExcludesOtherProcessesOnlyForTheSameDestination() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let scoped = ScopedTemporaryFileManager(root: root)
        let target = root.appendingPathComponent("model")
        var lease: VoiceModelDownloadWorkspace.SharedLease? = try VoiceModelDownloadWorkspace.targetLease(
            for: target, fileManager: scoped)
        XCTAssertNotNil(lease)
        XCTAssertThrowsError(try VoiceModelDownloadWorkspace.targetLease(for: target, fileManager: scoped))
        let firstLock = try XCTUnwrap(fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1],'a');\ntry: fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)\nexcept BlockingIOError: sys.exit(0)\nsys.exit(1)", firstLock.path]
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        let other = try VoiceModelDownloadWorkspace.targetLease(for: root.appendingPathComponent("other"), fileManager: scoped)
        withExtendedLifetime(other) {}
        lease = nil
        let retry = try VoiceModelDownloadWorkspace.targetLease(for: target, fileManager: scoped)
        withExtendedLifetime(retry) {}
    }

    func testSharedWorkspaceLeaseBlocksCleanupUntilReleased() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let scoped = ScopedTemporaryFileManager(root: root)
        var lease: VoiceModelDownloadWorkspace.SharedLease? = try VoiceModelDownloadWorkspace.sharedLease(fileManager: scoped)
        XCTAssertNotNil(lease)
        XCTAssertNil(try VoiceModelDownloadWorkspace.withExclusiveLease(fileManager: scoped) { true })
        lease = nil
        XCTAssertEqual(try VoiceModelDownloadWorkspace.withExclusiveLease(fileManager: scoped) { true }, true)
    }

    func testNativeRemovalRejectsActiveInstallation() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let scoped = ScopedTemporaryFileManager(root: root)
        let lease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: scoped)
        let installer = VoiceModelInstaller(fileManager: scoped)
        let model = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "fermion.phonon2"))
        do {
            try await installer.removeNativeModel(model)
            XCTFail("Removal must not race with installation.")
        } catch VoiceModelInstallerError.runtimeCleanupFailed {
            // The shared lease prevents removal before touching model files.
        }
        withExtendedLifetime(lease) {}
    }

    func testCleanupCanRetryAfterSuspendedInstallationIsCancelled() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let scoped = ScopedTemporaryFileManager(root: root)
        let started = expectation(description: "installation holds workspace")
        let installation = Task.detached { @Sendable in
            let lease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: scoped)
            defer { withExtendedLifetime(lease) {} }
            started.fulfill()
            try await Task.sleep(for: .seconds(60))
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertNil(try VoiceModelDownloadWorkspace.withExclusiveLease(fileManager: scoped) { true })
        installation.cancel()
        do {
            try await installation.value
            XCTFail("The suspended installation should be cancelled.")
        } catch is CancellationError {
            // Cancellation releases the shared workspace before cleanup is retried.
        }
        XCTAssertEqual(try VoiceModelDownloadWorkspace.withExclusiveLease(fileManager: scoped) { true }, true)
    }

    func testDownloadDoesNotWaitForCleanupAndStartAfterItFinishes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import fcntl,sys,time; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_EX); print('ready',flush=True); time.sleep(3)", root.appendingPathComponent("cortexa-voice-model-workspace.lock").path]
        let output = Pipe()
        child.standardOutput = output
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        XCTAssertEqual(String(data: output.fileHandleForReading.readData(ofLength: 6), encoding: .utf8), "ready\n")
        let started = ContinuousClock.now
        XCTAssertThrowsError(try VoiceModelDownloadWorkspace.makeTemporaryDirectory(
            fileManager: ScopedTemporaryFileManager(root: root)))
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: root.path).contains {
            $0.hasPrefix(VoiceModelDownloadWorkspace.temporaryDirectoryPrefix)
        })
    }

    func testCleanupHonorsDownloadLeaseHeldByAnotherProcess() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let models = root.appendingPathComponent("models", isDirectory: true)
        let partial = models.appendingPathComponent(".cortexa-model-download-model.partial")
        let interrupted = root.appendingPathComponent("cortexa-voice-model-download-other", isDirectory: true)
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        try fm.createDirectory(at: interrupted, withIntermediateDirectories: true)
        try Data("active".utf8).write(to: partial)
        defer { try? fm.removeItem(at: root) }
        let scoped = ScopedTemporaryFileManager(root: root)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_SH); print('ready',flush=True); sys.stdin.read(1)",
                           root.appendingPathComponent("cortexa-voice-model-workspace.lock").path]
        let input = Pipe()
        let output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        XCTAssertEqual(String(data: output.fileHandleForReading.readData(ofLength: 6), encoding: .utf8), "ready\n")
        try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
            in: models, temporaryDirectoryURL: root, fileManager: scoped)
        XCTAssertTrue(fm.fileExists(atPath: partial.path))
        XCTAssertTrue(fm.fileExists(atPath: interrupted.path))
        try input.fileHandleForWriting.write(contentsOf: Data("x".utf8))
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
            in: models, temporaryDirectoryURL: root, fileManager: scoped)
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        XCTAssertFalse(fm.fileExists(atPath: interrupted.path))
    }
    #endif

    func testCleanupKeepsActiveDownloadDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let scoped = ScopedTemporaryFileManager(root: root)
        let active = try VoiceModelDownloadWorkspace.makeTemporaryDirectory(fileManager: scoped)
        defer { try? VoiceModelDownloadWorkspace.removeTemporaryDirectory(active, fileManager: scoped) }
        let models = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
            in: models, temporaryDirectoryURL: root, fileManager: scoped)
        XCTAssertTrue(fm.fileExists(atPath: active.path))
    }

    func testCleanupKeepsActiveModelStagingFile() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let models = root.appendingPathComponent("models", isDirectory: true)
        let temporary = root.appendingPathComponent("temporary", isDirectory: true)
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try Data("model".utf8).write(to: source)
        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "staging exists")
        let blocking = BlockingCopyFileManager(gate: gate, started: started)
        let install = Task.detached {
            try VoiceModelDownloadWorkspace.installDownloadedModel(
                from: source, named: "model.bin", in: models, fileManager: blocking)
        }
        await fulfillment(of: [started], timeout: 2)
        let partial = try XCTUnwrap(fm.contentsOfDirectory(at: models, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(".cortexa-model-download-model.bin.") })
        do {
            try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
                in: models, temporaryDirectoryURL: temporary, fileManager: fm)
            XCTAssertTrue(fm.fileExists(atPath: partial.path))
        } catch {
            gate.signal()
            throw error
        }
        gate.signal()
        try await install.value
        XCTAssertEqual(try Data(contentsOf: models.appendingPathComponent("model.bin")), Data("model".utf8))
    }

    func testCleanupRemovesInterruptedDownloadArtifactsWithoutTouchingInstalledModels() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(
            "voice_model_workspace_cleanup_\(UUID().uuidString)",
            isDirectory: true
        )
        let temporaryDirectory = root.appendingPathComponent("temporary", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        let interruptedDirectory = temporaryDirectory.appendingPathComponent(
            "cortexa-voice-model-download-interrupted",
            isDirectory: true
        )
        let legacyDirectory = temporaryDirectory.appendingPathComponent(
            "voice-model-download-legacy",
            isDirectory: true
        )
        let unrelatedDirectory = temporaryDirectory.appendingPathComponent(
            "unrelated-download",
            isDirectory: true
        )
        let partialModel = modelsDirectory.appendingPathComponent(
            ".cortexa-model-download-ggml-small.bin.partial"
        )
        let installedModel = modelsDirectory.appendingPathComponent("ggml-base.bin")

        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: interruptedDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: unrelatedDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try Data("interrupted".utf8).write(to: partialModel)
        try Data("installed".utf8).write(to: installedModel)

        try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
            in: modelsDirectory,
            temporaryDirectoryURL: temporaryDirectory,
            fileManager: fileManager
        )

        XCTAssertFalse(fileManager.fileExists(atPath: interruptedDirectory.path))
        XCTAssertFalse(fileManager.fileExists(atPath: legacyDirectory.path))
        XCTAssertFalse(fileManager.fileExists(atPath: partialModel.path))
        XCTAssertTrue(fileManager.fileExists(atPath: unrelatedDirectory.path))
        XCTAssertEqual(try Data(contentsOf: installedModel), Data("installed".utf8))
    }

    func testInstallDownloadedModelAtomicallyPromotesStagingFile() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(
            "voice_model_workspace_promotion_\(UUID().uuidString)",
            isDirectory: true
        )
        let downloadsDirectory = root.appendingPathComponent("downloads", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        let downloadedModel = downloadsDirectory.appendingPathComponent("ggml-small.bin")
        let targetModel = modelsDirectory.appendingPathComponent("ggml-small.bin")
        let stagingModel = modelsDirectory.appendingPathComponent(
            ".cortexa-model-download-ggml-small.bin.partial"
        )

        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try Data("complete-model".utf8).write(to: downloadedModel)

        try VoiceModelDownloadWorkspace.installDownloadedModel(
            from: downloadedModel,
            named: "ggml-small.bin",
            in: modelsDirectory,
            fileManager: fileManager
        )

        XCTAssertEqual(try Data(contentsOf: targetModel), Data("complete-model".utf8))
        XCTAssertFalse(fileManager.fileExists(atPath: stagingModel.path))
    }

    func testInstallDownloadedModelAtomicallyReplacesAnExistingCompleteModel() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(
            "voice_model_workspace_replace_\(UUID().uuidString)",
            isDirectory: true
        )
        let downloadsDirectory = root.appendingPathComponent("downloads", isDirectory: true)
        let modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        let downloadedModel = downloadsDirectory.appendingPathComponent("ggml-small.bin")
        let targetModel = modelsDirectory.appendingPathComponent("ggml-small.bin")
        let stagingModel = modelsDirectory.appendingPathComponent(
            ".cortexa-model-download-ggml-small.bin.partial"
        )

        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try Data("new-complete-model".utf8).write(to: downloadedModel)
        try Data("previous-complete-model".utf8).write(to: targetModel)

        try VoiceModelDownloadWorkspace.installDownloadedModel(
            from: downloadedModel,
            named: "ggml-small.bin",
            in: modelsDirectory,
            fileManager: fileManager
        )

        XCTAssertEqual(try Data(contentsOf: targetModel), Data("new-complete-model".utf8))
        XCTAssertFalse(fileManager.fileExists(atPath: stagingModel.path))
    }

    func testFailedStagingPreservesExistingInstalledModel() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(
            "voice_model_workspace_failure_\(UUID().uuidString)",
            isDirectory: true
        )
        let modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        let missingDownload = root.appendingPathComponent("downloads/missing.bin")
        let targetModel = modelsDirectory.appendingPathComponent("ggml-small.bin")
        let stagingModel = modelsDirectory.appendingPathComponent(
            ".cortexa-model-download-ggml-small.bin.partial"
        )

        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try Data("previous-complete-model".utf8).write(to: targetModel)
        try Data("interrupted-staging-model".utf8).write(to: stagingModel)

        XCTAssertThrowsError(
            try VoiceModelDownloadWorkspace.installDownloadedModel(
                from: missingDownload,
                named: "ggml-small.bin",
                in: modelsDirectory,
                fileManager: fileManager
            )
        )

        XCTAssertEqual(try Data(contentsOf: targetModel), Data("previous-complete-model".utf8))
        // A previous process's partial is handled by the coordinated cleanup sweep.
        XCTAssertTrue(fileManager.fileExists(atPath: stagingModel.path))
        try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
            in: modelsDirectory, temporaryDirectoryURL: root, fileManager: fileManager)
        XCTAssertFalse(fileManager.fileExists(atPath: stagingModel.path))
    }
}

private final class ScopedTemporaryFileManager: FileManager, @unchecked Sendable {
    let root: URL
    init(root: URL) { self.root = root; super.init() }
    override var temporaryDirectory: URL { root }
}

private final class BlockingCopyFileManager: FileManager, @unchecked Sendable {
    let gate: DispatchSemaphore
    let started: XCTestExpectation
    init(gate: DispatchSemaphore, started: XCTestExpectation) {
        self.gate = gate
        self.started = started
        super.init()
    }
    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        try super.copyItem(at: srcURL, to: dstURL)
        started.fulfill()
        gate.wait()
    }
}
#endif
