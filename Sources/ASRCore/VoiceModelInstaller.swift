import Foundation
import CryptoKit
import os
#if canImport(Darwin)
import Darwin
#endif

public enum VoiceModelInstallerError: Error, LocalizedError {
    case unsupportedProvider(String)
    case modelNotDownloadable(String)
    case missingDownloadURL(String)
    case missingLocalFileName(String)
    case removalWouldLeaveNoDefaultModel
    case downloadFailed(String)
    case runtimeInstallFailed(String)
    case runtimeCleanupFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedProvider(let providerID):
            return "Voice provider \(providerID) is not supported for local installation."
        case .modelNotDownloadable(let modelID):
            return "Voice model \(modelID) cannot be downloaded."
        case .missingDownloadURL(let modelID):
            return "Voice model \(modelID) has no download URL."
        case .missingLocalFileName(let modelID):
            return "Voice model \(modelID) has no local file mapping."
        case .removalWouldLeaveNoDefaultModel:
            return "The default bundled model must remain installed."
        case .downloadFailed(let modelID):
            return "The NVIDIA model download for \(modelID) did not produce a usable GGUF file."
        case .runtimeInstallFailed(let reason):
            return "The Cortexa-managed NVIDIA NeMo-Speech runtime could not be installed: \(reason)"
        case .runtimeCleanupFailed(let reason):
            return "The Cortexa-managed NVIDIA NeMo-Speech runtime could not be removed: \(reason)"
        }
    }
}

private final class ActiveVoiceModelDownloads: @unchecked Sendable {
    let lock = NSLock()
    var paths: Set<String> = []
    var leases: [String: Int32] = [:]
}

enum VoiceModelDownloadWorkspace {
    private static let active = ActiveVoiceModelDownloads()
    static let temporaryDirectoryPrefix = "cortexa-voice-model-download-"
    static let legacyTemporaryDirectoryPrefix = "voice-model-download-"
    static let partialFilePrefix = ".cortexa-model-download-"
    static let partialFileSuffix = ".partial"

    // Keep the lock file in the user's temporary directory. Never unlink it: other
    // processes may still hold the inode, and unlinking would split the lock domain.
    private static func acquireLease(fileManager: FileManager, exclusive: Bool) throws -> Int32? {
        #if canImport(Darwin)
        let url = fileManager.temporaryDirectory.appendingPathComponent("cortexa-voice-model-workspace.lock")
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let operation = (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB
        guard flock(fd, operation) == 0 else {
            let failure = errno
            close(fd)
            if failure == EWOULDBLOCK || failure == EAGAIN { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return fd
        #else
        throw VoiceModelInstallerError.runtimeInstallFailed("Workspace locking is unavailable on this platform.")
        #endif
    }

    private static func releaseLease(_ fd: Int32) {
        #if canImport(Darwin)
        _ = flock(fd, LOCK_UN)
        _ = close(fd)
        #endif
    }

    static func withExclusiveLease<T>(fileManager: FileManager, operation: () throws -> T) throws -> T? {
        guard let lease = try acquireLease(fileManager: fileManager, exclusive: true) else { return nil }
        defer { releaseLease(lease) }
        return try operation()
    }

    /// Holds the workspace open across suspension points until installation and cleanup finish.
    final class SharedLease: @unchecked Sendable {
        private let descriptor: Int32

        fileprivate init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        deinit {
            VoiceModelDownloadWorkspace.releaseLease(descriptor)
        }
    }

    static func sharedLease(fileManager: FileManager) throws -> SharedLease {
        guard let descriptor = try acquireLease(fileManager: fileManager, exclusive: false) else {
            throw VoiceModelInstallerError.runtimeInstallFailed("The model download workspace is being cleaned. Please try again.")
        }
        return SharedLease(descriptor: descriptor)
    }

    /// Locks a canonical destination across processes. Lock files must remain in place.
    static func targetLease(for destination: URL, fileManager: FileManager) throws -> SharedLease {
        #if canImport(Darwin)
        let path = destination.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let lockURL = fileManager.temporaryDirectory.appendingPathComponent("cortexa-model-target-" + digest + ".lock")
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            close(descriptor)
            if failure == EWOULDBLOCK || failure == EAGAIN {
                throw VoiceModelInstallerError.runtimeInstallFailed("Installation already in progress: \(destination.lastPathComponent)")
            }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return SharedLease(descriptor: descriptor)
        #else
        throw VoiceModelInstallerError.runtimeInstallFailed("Workspace locking is unavailable on this platform.")
        #endif
    }

    static func makeTemporaryDirectory(fileManager: FileManager) throws -> URL {
        guard let lease = try acquireLease(fileManager: fileManager, exclusive: false) else {
            throw VoiceModelInstallerError.runtimeInstallFailed("The model download workspace is being cleaned. Please try again.")
        }
        var registered = false
        defer { if !registered { releaseLease(lease) } }
        active.lock.lock()
        defer { active.lock.unlock() }
        let directory = fileManager.temporaryDirectory.appendingPathComponent(
            temporaryDirectoryPrefix + UUID().uuidString,
            isDirectory: true
        )
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        active.paths.insert(directory.standardizedFileURL.path)
        active.leases[directory.standardizedFileURL.path] = lease
        registered = true
        return directory
    }

    static func removeTemporaryDirectory(_ directory: URL, fileManager: FileManager) throws {
        active.lock.lock()
        defer { active.lock.unlock() }
        defer {
            active.paths.remove(directory.standardizedFileURL.path)
            if let lease = active.leases.removeValue(forKey: directory.standardizedFileURL.path) {
                releaseLease(lease)
            }
        }
        try fileManager.removeItem(at: directory)
    }

    static func removeInterruptedArtifacts(
        in modelsDirectoryURL: URL,
        temporaryDirectoryURL: URL,
        fileManager: FileManager
    ) throws {
        guard let lease = try acquireLease(fileManager: fileManager, exclusive: true) else { return }
        defer { releaseLease(lease) }
        active.lock.lock()
        defer { active.lock.unlock() }
        let temporaryDirectoryEntries = try fileManager.contentsOfDirectory(
            at: temporaryDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        for entry in temporaryDirectoryEntries where !active.paths.contains(entry.standardizedFileURL.path) && isInterruptedTemporaryDirectory(
            entry,
            fileManager: fileManager
        ) {
            try fileManager.removeItem(at: entry)
        }

        guard fileManager.fileExists(atPath: modelsDirectoryURL.path) else { return }
        let modelEntries = try fileManager.contentsOfDirectory(
            at: modelsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: []
        )
        for entry in modelEntries where !active.paths.contains(entry.standardizedFileURL.path) && isPartialModelFile(entry) {
            try fileManager.removeItem(at: entry)
        }
    }

    static func installDownloadedModel(
        from downloadedModelURL: URL,
        named localFileName: String,
        in modelsDirectoryURL: URL,
        fileManager: FileManager
    ) throws {
        guard let lease = try acquireLease(fileManager: fileManager, exclusive: false) else {
            throw VoiceModelInstallerError.runtimeInstallFailed("The model download workspace is being cleaned. Please try again.")
        }
        defer { releaseLease(lease) }
        let targetURL = modelsDirectoryURL.appendingPathComponent(localFileName)
        let stagingURL = modelsDirectoryURL.appendingPathComponent(
            partialFilePrefix + localFileName + "." + UUID().uuidString + partialFileSuffix
        )
        active.lock.lock()
        guard active.paths.insert(targetURL.standardizedFileURL.path).inserted else {
            active.lock.unlock()
            throw VoiceModelInstallerError.runtimeInstallFailed("Installation already in progress: \(localFileName)")
        }
        active.lock.unlock()
        defer {
            active.lock.lock()
            active.paths.remove(targetURL.standardizedFileURL.path)
            active.lock.unlock()
        }
        if fileManager.fileExists(atPath: stagingURL.path) {
            try fileManager.removeItem(at: stagingURL)
        }
        do {
            try fileManager.copyItem(at: downloadedModelURL, to: stagingURL)
            if fileManager.fileExists(atPath: targetURL.path) {
                _ = try fileManager.replaceItemAt(
                    targetURL,
                    withItemAt: stagingURL,
                    backupItemName: nil,
                    options: []
                )
            } else {
                try fileManager.moveItem(at: stagingURL, to: targetURL)
            }
        } catch {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try? fileManager.removeItem(at: stagingURL)
            }
            throw error
        }
    }

    private static func isInterruptedTemporaryDirectory(
        _ url: URL,
        fileManager: FileManager
    ) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(temporaryDirectoryPrefix)
            || name.hasPrefix(legacyTemporaryDirectoryPrefix)
        else {
            return false
        }
        var isDirectory = ObjCBool(false)
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private static func isPartialModelFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(partialFilePrefix) && name.hasSuffix(partialFileSuffix)
    }

    static func isPartialModelFile(_ name: String, for modelFileName: String) -> Bool {
        let prefix = partialFilePrefix + modelFileName
        guard name.hasPrefix(prefix), name.hasSuffix(partialFileSuffix) else { return false }
        let suffix = name.dropFirst(prefix.count).dropLast(partialFileSuffix.count)
        if suffix.isEmpty { return true }
        guard suffix.first == "." else { return false }
        return UUID(uuidString: String(suffix.dropFirst())) != nil
    }
}

public actor VoiceModelInstaller {
    private let fileManager: FileManager
    private let suppressionStore: VoiceModelSuppressionStore

    public nonisolated static func isManagedPartialDownload(_ name: String, modelFileName: String) -> Bool {
        VoiceModelDownloadWorkspace.isPartialModelFile(name, for: modelFileName)
    }

    public nonisolated static func withExclusiveDownloadWorkspace<T>(
        fileManager: FileManager, operation: () throws -> T
    ) throws -> T? {
        try VoiceModelDownloadWorkspace.withExclusiveLease(fileManager: fileManager, operation: operation)
    }

    public init(
        fileManager: FileManager = .default,
        suppressionStore: VoiceModelSuppressionStore = .shared
    ) {
        self.fileManager = fileManager
        self.suppressionStore = suppressionStore
    }

    public func nemoRuntimeStatus() async -> NemoSpeechRuntimeStatus {
        NemoSpeechRuntimeManager.cachedStatus(fileManager: fileManager)
    }

    public func installNemoRuntime(
        progressHandler: (@Sendable (VoiceModelInstallProgress) -> Void)? = nil
    ) async throws -> URL {
        let workspaceLease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: fileManager)
        defer { withExtendedLifetime(workspaceLease) {} }
        defer { NemoSpeechRuntimeManager.invalidateStatusCache() }
        return try await NemoSpeechRuntimeManager.install(isolation: self, fileManager: fileManager, progressHandler: progressHandler)
    }

    public func cleanupUnusedNemoRuntime() throws {
        defer { NemoSpeechRuntimeManager.invalidateStatusCache() }
        try withModelCleanupWorkspace {
            try NemoSpeechRuntimeManager.removeManagedRuntimeIfUnused(fileManager: fileManager)
        }
    }

    private func withModelCleanupWorkspace<T>(_ operation: () throws -> T) throws -> T {
        guard let result = try VoiceModelDownloadWorkspace.withExclusiveLease(fileManager: fileManager, operation: operation) else {
            throw VoiceModelInstallerError.runtimeCleanupFailed("A model installation is in progress. Please retry after it finishes.")
        }
        return result
    }

    public func installedRuntime(appName: String = "WisprLocal") throws -> InstalledWhisperRuntime {
        try syncRuntimeCLI(appName: appName)
    }

    public func syncRuntimeCLI(appName: String = "WisprLocal") throws -> InstalledWhisperRuntime {
        let runtime = try BundledWhisperRuntimeInstaller.installBundledRuntime(
            appName: appName,
            syncModels: false,
            suppressedBundledModelFileNames: suppressionStore.suppressedFileNames()
        )
        try VoiceModelDownloadWorkspace.removeInterruptedArtifacts(
            in: runtime.modelsDirectoryURL,
            temporaryDirectoryURL: fileManager.temporaryDirectory,
            fileManager: fileManager
        )
        return runtime
    }

    public func installedWhisperModelFileNames(appName: String = "WisprLocal") throws -> Set<String>
    {
        let runtime = try syncRuntimeCLI(appName: appName)
        return Set(runtime.availableModelFileNames)
    }

    public func install(
        _ descriptor: VoiceModelDescriptor,
        appName: String = "WisprLocal",
        progressHandler: (@Sendable (VoiceModelInstallProgress) -> Void)? = nil
    ) async throws -> InstalledWhisperRuntime {
        if descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue {
            let hadRuntime = NemoSpeechRuntimeManager.status(fileManager: fileManager).isAvailable
            do {
                return try await installParakeetWithWorkspace(descriptor, progressHandler: progressHandler)
            } catch {
                if !hadRuntime {
                    do {
                        try cleanupUnusedNemoRuntime()
                    } catch let cleanupError {
                        throw VoiceModelInstallerError.runtimeInstallFailed(
                            "Model installation failed (\(error.localizedDescription)); runtime cleanup could not finish (\(cleanupError.localizedDescription)).")
                    }
                }
                throw error
            }
        }
        let workspaceLease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: fileManager)
        defer { withExtendedLifetime(workspaceLease) {} }
        guard descriptor.providerID == VoiceProviderID.whisperCpp.rawValue else {
            throw VoiceModelInstallerError.unsupportedProvider(descriptor.providerID)
        }
        guard descriptor.installState != .unavailable else {
            throw VoiceModelInstallerError.modelNotDownloadable(descriptor.id)
        }
        guard let localFileName = descriptor.localFileName else {
            throw VoiceModelInstallerError.missingLocalFileName(descriptor.id)
        }
        guard let downloadIdentifier = descriptor.downloadIdentifier else {
            throw VoiceModelInstallerError.missingDownloadURL(descriptor.id)
        }

        progressHandler?(
            VoiceModelInstallProgress(phase: .preparing, fractionCompleted: 0)
        )

        let runtime = try installedRuntime(appName: appName)
        let targetLease = try VoiceModelDownloadWorkspace.targetLease(
            for: runtime.modelsDirectoryURL.appendingPathComponent(localFileName), fileManager: fileManager)
        defer { withExtendedLifetime(targetLease) {} }
        suppressionStore.clearSuppression(for: localFileName)
        let currentRuntime = try installedRuntime(appName: appName)
        if currentRuntime.availableModelFileNames.contains(localFileName) {
            progressHandler?(
                VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 1)
            )
            return currentRuntime
        }

        let downloadURL = URL(
            string:
                "https://huggingface.co/\(LocalVoiceModelCatalog.whisperModelRepository)/resolve/\(LocalVoiceModelCatalog.whisperModelRevision)/ggml-\(downloadIdentifier).bin"
        )!
        let tempDirectory = try VoiceModelDownloadWorkspace.makeTemporaryDirectory(
            fileManager: fileManager
        )
        defer { try? VoiceModelDownloadWorkspace.removeTemporaryDirectory(tempDirectory, fileManager: fileManager) }

        let destinationURL = tempDirectory.appendingPathComponent(localFileName)
        let downloadClient = VoiceModelDownloadClient(fileManager: fileManager)
        try await downloadClient.download(
            from: downloadURL,
            to: destinationURL,
            expectedDownloadBytes: descriptor.expectedDownloadBytes
        ) { progress in
            progressHandler?(progress)
        }
        try Task.checkCancellation()

        progressHandler?(
            VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 0.99)
        )

        try VoiceModelDownloadWorkspace.installDownloadedModel(
            from: destinationURL,
            named: localFileName,
            in: runtime.modelsDirectoryURL,
            fileManager: fileManager
        )
        let installedModelURL = runtime.modelsDirectoryURL.appendingPathComponent(localFileName)
        try VoiceModelArtifactProvenanceStore.write(
            VoiceModelArtifactProvenance(
                modelID: descriptor.id,
                runtimeID: descriptor.runtimeID ?? "whisper.cpp",
                repository: LocalVoiceModelCatalog.whisperModelRepository,
                revision: LocalVoiceModelCatalog.whisperModelRevision,
                runtimeVersion: nil),
            for: installedModelURL,
            isDirectory: false,
            fileManager: fileManager)

        progressHandler?(
            VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 1)
        )

        return try installedRuntime(appName: appName)
    }

    public func installedParakeetModelFileNames() throws -> Set<String> {
        let directory = try parakeetModelsDirectory()
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let entries = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return Set(entries.filter { $0.pathExtension == "gguf" }.map { $0.lastPathComponent })
    }

    public static func parakeetModelURL(fileName: String) throws -> URL {
        let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return cache.appendingPathComponent("NeMoSpeech/models", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    public func removeParakeet(_ descriptor: VoiceModelDescriptor) throws {
        defer { NemoSpeechRuntimeManager.invalidateStatusCache() }
        guard descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue,
            let localFileName = descriptor.localFileName
        else { throw VoiceModelInstallerError.unsupportedProvider(descriptor.providerID) }
        try withModelCleanupWorkspace {
            NemoRuntimeAccess.lock.lock(); defer { NemoRuntimeAccess.lock.unlock() }
            let target = try parakeetModelsDirectory().appendingPathComponent(localFileName)
            try VoiceModelArtifactProvenanceStore.remove(
                for: target,
                isDirectory: false,
                fileManager: fileManager)
            if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
            do {
                try NemoSpeechRuntimeManager.removeManagedRuntimeIfUnused(fileManager: fileManager)
            } catch {
                throw VoiceModelInstallerError.runtimeCleanupFailed(error.localizedDescription)
            }
        }
    }

    private func installParakeetWithWorkspace(
        _ descriptor: VoiceModelDescriptor,
        progressHandler: (@Sendable (VoiceModelInstallProgress) -> Void)?
    ) async throws -> InstalledWhisperRuntime {
        let lease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: fileManager)
        defer { withExtendedLifetime(lease) {} }
        guard let fileName = descriptor.localFileName else {
            throw VoiceModelInstallerError.missingLocalFileName(descriptor.id)
        }
        let targetLease = try VoiceModelDownloadWorkspace.targetLease(
            for: parakeetModelsDirectory().appendingPathComponent(fileName), fileManager: fileManager)
        defer { withExtendedLifetime(targetLease) {} }
        return try await installParakeet(descriptor, progressHandler: progressHandler)
    }

    private func installParakeet(
        _ descriptor: VoiceModelDescriptor,
        progressHandler: (@Sendable (VoiceModelInstallProgress) -> Void)?
    ) async throws -> InstalledWhisperRuntime {
        defer { NemoSpeechRuntimeManager.invalidateStatusCache() }
        guard descriptor.installState != .unavailable else {
            throw VoiceModelInstallerError.modelNotDownloadable(descriptor.id)
        }
        guard let localFileName = descriptor.localFileName else {
            throw VoiceModelInstallerError.missingLocalFileName(descriptor.id)
        }
        let hadCompatibleRuntime = NemoSpeechRuntimeManager.status(fileManager: fileManager).isAvailable
        if !hadCompatibleRuntime {
            progressHandler?(VoiceModelInstallProgress(phase: .installingRuntime, fractionCompleted: 0))
            _ = try await NemoSpeechRuntimeManager.install(isolation: self, fileManager: fileManager, progressHandler: progressHandler)
        }
        progressHandler?(VoiceModelInstallProgress(phase: .preparing, fractionCompleted: 0))
        let modelDirectory = try parakeetModelsDirectory()
        if try installedParakeetModelFileNames().contains(localFileName) {
            progressHandler?(VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 1))
            return try installedRuntime()
        }
        let sourceURL = URL(
            string: "https://huggingface.co/\(LocalVoiceModelCatalog.parakeetModelRepository)/resolve/\(LocalVoiceModelCatalog.parakeetModelRevision)/\(localFileName)")!
        let temporaryDirectory = try VoiceModelDownloadWorkspace.makeTemporaryDirectory(fileManager: fileManager)
        defer { try? VoiceModelDownloadWorkspace.removeTemporaryDirectory(temporaryDirectory, fileManager: fileManager) }
        let downloadedURL = temporaryDirectory.appendingPathComponent(localFileName)
        let downloadClient = VoiceModelDownloadClient(fileManager: fileManager)
        try await downloadClient.download(from: sourceURL, to: downloadedURL, expectedDownloadBytes: descriptor.expectedDownloadBytes) { progress in
            progressHandler?(progress)
        }
        try Task.checkCancellation()
        let header = try Data(contentsOf: downloadedURL, options: .mappedIfSafe).prefix(4)
        guard header.elementsEqual([0x47, 0x47, 0x55, 0x46]) else {
            throw VoiceModelInstallerError.downloadFailed(descriptor.id)
        }
        try VoiceModelDownloadWorkspace.installDownloadedModel(
            from: downloadedURL,
            named: localFileName,
            in: modelDirectory,
            fileManager: fileManager
        )
        try VoiceModelArtifactProvenanceStore.write(
            VoiceModelArtifactProvenance(
                modelID: descriptor.id,
                runtimeID: descriptor.runtimeID ?? "nemo-speech",
                repository: LocalVoiceModelCatalog.parakeetModelRepository,
                revision: LocalVoiceModelCatalog.parakeetModelRevision,
                runtimeVersion: NemoSpeechRuntimeManager.version),
            for: modelDirectory.appendingPathComponent(localFileName),
            isDirectory: false,
            fileManager: fileManager)
        progressHandler?(VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 1))
        return try installedRuntime()
    }

    private func parakeetModelsDirectory() throws -> URL {
        let cache = try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = cache.appendingPathComponent("NeMoSpeech/models", isDirectory: true)
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    public static func resolveNemoSpeechCLI() -> URL? {
        NemoSpeechRuntimeManager.cachedStatus(fileManager: .default).cliURL
    }

    public static func nemoRuntimeStatusSnapshot() -> NemoSpeechRuntimeStatus {
        NemoSpeechRuntimeManager.cachedStatus(fileManager: .default)
    }

    public func remove(_ descriptor: VoiceModelDescriptor, appName: String = "WisprLocal") throws
        -> InstalledWhisperRuntime
    {
        if descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue {
            try removeParakeet(descriptor)
            return try installedRuntime(appName: appName)
        }
        guard descriptor.providerID == VoiceProviderID.whisperCpp.rawValue else {
            throw VoiceModelInstallerError.unsupportedProvider(descriptor.providerID)
        }
        guard let localFileName = descriptor.localFileName else {
            throw VoiceModelInstallerError.missingLocalFileName(descriptor.id)
        }

        let runtime = try installedRuntime(appName: appName)
        if localFileName == runtime.defaultModelFileName {
            throw VoiceModelInstallerError.removalWouldLeaveNoDefaultModel
        }

        return try withModelCleanupWorkspace {
            let targetURL = runtime.modelsDirectoryURL.appendingPathComponent(localFileName)
            try VoiceModelArtifactProvenanceStore.remove(
                for: targetURL,
                isDirectory: false,
                fileManager: fileManager)
            if fileManager.fileExists(atPath: targetURL.path) {
                try fileManager.removeItem(at: targetURL)
            }

            if descriptor.installState != .bundled && descriptor.installState != .requiredFirstRun {
                suppressionStore.suppress(localFileName)
            }

            let remaining = try fileManager.contentsOfDirectory(
                at: runtime.modelsDirectoryURL, includingPropertiesForKeys: nil
            )
            .filter { $0.pathExtension.lowercased() == "bin" }
            .map(\.lastPathComponent)
            .sorted()

            return InstalledWhisperRuntime(
                rootDirectoryURL: runtime.rootDirectoryURL,
                cliURL: runtime.cliURL,
                modelsDirectoryURL: runtime.modelsDirectoryURL,
                availableModelFileNames: remaining,
                defaultModelFileName: runtime.defaultModelFileName,
                manifest: runtime.manifest
            )
        }
    }
}

public struct NemoSpeechRuntimeStatus: Sendable, Equatable {
    public let cliURL: URL?
    public let version: String?
    public let isManaged: Bool
    public let diagnostic: String?
    public var isAvailable: Bool { cliURL != nil }
}

enum NemoRuntimeAccess {
    static let lock = NSRecursiveLock()
}

enum NemoSpeechRuntimeManager {
    static let version = "0.1.0"
    static let expectedSHA256 = "f1dff4f9dd9c96214f8cb78b982812459132df8a4ad1a42409fd94de4a366244"
    static let archiveURL = URL(string: "https://github.com/NVIDIA/NeMo-Speech.cpp/releases/download/v0.1.0/nemo-speech-0.1.0-macos-aarch64-metal.tar.gz")!
    private struct StatusCache: Sendable {
        var value: CachedStatus?
        var generation: UInt64 = 0
    }

    private static let cache = OSAllocatedUnfairLock(initialState: StatusCache())
    private struct CachedStatus {
        let status: NemoSpeechRuntimeStatus
        let checkedAt: Date
        let executableFingerprint: String?
    }

    static func cachedStatus(fileManager: FileManager) -> NemoSpeechRuntimeStatus {
        let (cached, generation) = cache.withLock { ($0.value, $0.generation) }
        if let cached,
           Date().timeIntervalSince(cached.checkedAt) < 30,
           cached.status.cliURL.map({ cli in
               fileManager.isExecutableFile(atPath: cli.path)
                   && executableFingerprint(cli, fileManager: fileManager) == cached.executableFingerprint
           }) ?? true {
            return cached.status
        }
        let current = status(fileManager: fileManager)
        let updated = CachedStatus(
            status: current,
            checkedAt: Date(),
            executableFingerprint: current.cliURL.flatMap {
                executableFingerprint($0, fileManager: fileManager)
            })
        cache.withLock { state in
            if state.generation == generation { state.value = updated }
        }
        return current
    }

    static func invalidateStatusCache() {
        cache.withLock { state in
            state.generation &+= 1
            state.value = nil
        }
    }

    private static func executableFingerprint(
        _ url: URL,
        fileManager: FileManager
    ) -> String? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let modificationDate = attributes[.modificationDate] as? Date,
              let fileSize = attributes[.size] as? NSNumber else {
            return nil
        }
        return "\(modificationDate.timeIntervalSince1970):\(fileSize.uint64Value)"
    }

    private struct Manifest: Codable {
        let managedBy: String
        let runtimeID: String
        let version: String
        let archiveSHA256: String
        let binaryRelativePath: String
    }

    static func status(fileManager: FileManager) -> NemoSpeechRuntimeStatus {
        #if os(macOS)
        let managed = managedDirectory(fileManager: fileManager)
        if let cli = validatedManagedCLI(in: managed, fileManager: fileManager), runtimeVersion(cli) == version {
            return NemoSpeechRuntimeStatus(cliURL: cli, version: version, isManaged: true, diagnostic: nil)
        }
        var incompatibleRuntime: (URL, String)?
        for candidate in externalCandidates() {
            guard fileManager.isExecutableFile(atPath: candidate.path), let foundVersion = runtimeVersion(candidate) else { continue }
            guard foundVersion == version else {
                incompatibleRuntime = (candidate, foundVersion)
                continue
            }
            return NemoSpeechRuntimeStatus(cliURL: candidate, version: foundVersion, isManaged: false, diagnostic: nil)
        }
        let diagnostic: String
        if let (url, foundVersion) = incompatibleRuntime {
            diagnostic = "Found NeMo-Speech \(foundVersion) at \(url.path); Cortexa supports \(version) and will leave the external runtime unchanged."
        } else {
            diagnostic = "NeMo-Speech \(version) runtime not found; supported managed download: macOS Apple Silicon Metal."
        }
        return NemoSpeechRuntimeStatus(cliURL: nil, version: nil, isManaged: false, diagnostic: diagnostic)
        #else
        _ = fileManager
        return NemoSpeechRuntimeStatus(
            cliURL: nil,
            version: nil,
            isManaged: false,
            diagnostic: "NeMo-Speech command-line runtime is available on macOS only.")
        #endif
    }

    static func install(isolation: isolated VoiceModelInstaller, fileManager: FileManager, progressHandler: (@Sendable (VoiceModelInstallProgress) -> Void)?) async throws -> URL {
        #if os(macOS)
        let workspaceLease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: fileManager)
        defer { withExtendedLifetime(workspaceLease) {} }
        let targetLease = try VoiceModelDownloadWorkspace.targetLease(
            for: managedDirectory(fileManager: fileManager), fileManager: fileManager)
        defer { withExtendedLifetime(targetLease) {} }
        if let cli = status(fileManager: fileManager).cliURL { return cli }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 14, isAppleSilicon else {
            throw VoiceModelInstallerError.runtimeInstallFailed("No validated NeMo-Speech release is available for this platform.")
        }
        progressHandler?(VoiceModelInstallProgress(phase: .installingRuntime, fractionCompleted: 0.05))
        let downloadDirectory = try VoiceModelDownloadWorkspace.makeTemporaryDirectory(fileManager: fileManager)
        defer { try? VoiceModelDownloadWorkspace.removeTemporaryDirectory(downloadDirectory, fileManager: fileManager) }
        let archive = downloadDirectory.appendingPathComponent("nemo-speech.tar.gz")
        let client = VoiceModelDownloadClient(fileManager: fileManager)
        try await client.download(from: archiveURL, to: archive, expectedDownloadBytes: nil) { progress in
            progressHandler?(VoiceModelInstallProgress(phase: .installingRuntime, fractionCompleted: progress.fractionCompleted * 0.65, receivedBytes: progress.receivedBytes, totalBytes: progress.totalBytes, isIndeterminate: progress.isIndeterminate))
        }
        try Task.checkCancellation()
        progressHandler?(VoiceModelInstallProgress(phase: .verifyingRuntime, fractionCompleted: 0.72))
        guard try FileSHA256.hex(at: archive) == expectedSHA256 else {
            throw VoiceModelInstallerError.runtimeInstallFailed("NeMo-Speech archive SHA-256 mismatch.")
        }
        let listing = try run("/usr/bin/tar", ["-tzf", archive.path])
        guard listing.split(separator: "\n").allSatisfy(safeArchivePath) else {
            throw VoiceModelInstallerError.runtimeInstallFailed("NeMo-Speech archive contains an unsafe path.")
        }
        let extraction = downloadDirectory.appendingPathComponent("extracted", isDirectory: true)
        try fileManager.createDirectory(at: extraction, withIntermediateDirectories: true)
        _ = try run("/usr/bin/tar", ["-xzf", archive.path, "-C", extraction.path])
        try Task.checkCancellation()
        let binaries = (fileManager.enumerator(at: extraction, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.lastPathComponent == "nemo-speech" && $0.deletingLastPathComponent().lastPathComponent == "bin" && fileManager.isExecutableFile(atPath: $0.path) }
        guard let binary = binaries.first else { throw VoiceModelInstallerError.runtimeInstallFailed("Validated archive does not contain bin/nemo-speech.") }
        let extractedRoot = binary.deletingLastPathComponent().deletingLastPathComponent()
        let base = managedDirectory(fileManager: fileManager).deletingLastPathComponent()
        let versioned = base.appendingPathComponent(version, isDirectory: true)
        let staging = base.appendingPathComponent(".\(version).installing-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        do {
            try fileManager.copyItem(at: extractedRoot, to: staging)
            let relative = binary.path.replacingOccurrences(of: extractedRoot.path + "/", with: "")
            let manifest = Manifest(managedBy: "Cortexa", runtimeID: "nemo-speech", version: version, archiveSHA256: expectedSHA256, binaryRelativePath: relative)
            let manifestData = try JSONEncoder().encode(manifest)
            try manifestData.write(to: staging.appendingPathComponent("cortexa-runtime.json"), options: .atomic)
            guard let stagedCLI = validatedManagedCLI(in: staging, fileManager: fileManager) else {
                throw VoiceModelInstallerError.runtimeInstallFailed("Installed archive is missing its Cortexa runtime manifest or executable at \(staging.path).")
            }
            let stagedVersion = runtimeVersion(stagedCLI)
            guard stagedVersion == version else {
                throw VoiceModelInstallerError.runtimeInstallFailed("Installed NeMo-Speech runtime at \(stagedCLI.path) reported version \(stagedVersion ?? "unavailable"), expected \(version).")
            }
            try Task.checkCancellation()
            progressHandler?(VoiceModelInstallProgress(phase: .verifyingRuntime, fractionCompleted: 0.95))
            try commit(staging: staging, to: versioned, fileManager: fileManager)
            return versioned.appendingPathComponent(relative)
        } catch {
            if fileManager.fileExists(atPath: staging.path) { try? fileManager.removeItem(at: staging) }
            throw error
        }
        #else
        _ = fileManager
        _ = progressHandler
        throw VoiceModelInstallerError.runtimeInstallFailed("NeMo-Speech command-line runtime can only be installed on macOS.")
        #endif
    }

    private static func commit(staging: URL, to destination: URL, fileManager: FileManager) throws {
        NemoRuntimeAccess.lock.lock(); defer { NemoRuntimeAccess.lock.unlock() }
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(version).previous-\(UUID().uuidString)", isDirectory: true)
        let hadPrevious = fileManager.fileExists(atPath: destination.path)
        if hadPrevious { try fileManager.moveItem(at: destination, to: backup) }
        do {
            try fileManager.moveItem(at: staging, to: destination)
            if hadPrevious { try fileManager.removeItem(at: backup) }
        } catch {
            if hadPrevious, !fileManager.fileExists(atPath: destination.path) {
                try fileManager.moveItem(at: backup, to: destination)
            }
            throw error
        }
    }

    static func removeManagedRuntimeIfUnused(fileManager: FileManager) throws {
        let cache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NeMoSpeech/models", isDirectory: true)
        try removeManagedRuntimeIfUnused(
            runtimeDirectory: managedDirectory(fileManager: fileManager),
            modelCacheDirectory: cache,
            fileManager: fileManager
        )
    }

    static func removeManagedRuntimeIfUnused(
        runtimeDirectory: URL,
        modelCacheDirectory: URL?,
        fileManager: FileManager
    ) throws {
        NemoRuntimeAccess.lock.lock(); defer { NemoRuntimeAccess.lock.unlock() }
        guard fileManager.fileExists(atPath: runtimeDirectory.path) else { return }
        let dependentModels = LocalVoiceModelCatalog.availableModels()
            .filter { $0.runtimeID == "nemo-speech" }
        let anyDependentModelInstalled = dependentModels.contains { descriptor in
            guard let fileName = descriptor.localFileName, let modelCacheDirectory else { return false }
            return fileManager.fileExists(atPath: modelCacheDirectory.appendingPathComponent(fileName).path)
        }
        guard !anyDependentModelInstalled else { return }
        guard validatedManagedCLI(in: runtimeDirectory, fileManager: fileManager) != nil else { return }
        try fileManager.removeItem(at: runtimeDirectory)
    }

    private static func managedDirectory(fileManager: FileManager) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Cortexa/Runtime/NeMo-Speech/\(version)", isDirectory: true)
    }

    #if arch(arm64)
    private static let isAppleSilicon = true
    #else
    private static let isAppleSilicon = false
    #endif

    private static func externalCandidates() -> [URL] {
        [
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Cortexa/Runtime/nemo-speech"),
            URL(fileURLWithPath: "/opt/homebrew/bin/nemo-speech"),
            URL(fileURLWithPath: "/usr/local/bin/nemo-speech"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/nemo-speech")
        ]
    }

    static func validatedManagedCLI(in directory: URL, fileManager: FileManager) -> URL? {
        let manifestURL = directory.appendingPathComponent("cortexa-runtime.json")
        guard let data = try? Data(contentsOf: manifestURL), let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.managedBy == "Cortexa", manifest.runtimeID == "nemo-speech", manifest.version == version,
              manifest.archiveSHA256 == expectedSHA256, !manifest.binaryRelativePath.hasPrefix("/"),
              !manifest.binaryRelativePath.split(separator: "/").contains("..") else { return nil }
        let cli = directory.appendingPathComponent(manifest.binaryRelativePath)
        return fileManager.isExecutableFile(atPath: cli.path) ? cli : nil
    }

    static func archiveMatchesChecksum(_ data: Data, expectedSHA256: String) -> Bool {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == expectedSHA256
    }

    private static func runtimeVersion(_ cli: URL) -> String? {
        #if os(macOS)
        guard let output = try? runVersionCheck(cli.path) else { return nil }
        guard let token = output.split(whereSeparator: { $0.isWhitespace }).last else { return nil }
        return token.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
        #else
        _ = cli
        return nil
        #endif
    }

    static func safeArchivePath(_ entry: Substring) -> Bool {
        !entry.hasPrefix("/") && !entry.split(separator: "/").contains("..")
    }

#if os(macOS)
    private static func runVersionCheck(_ executable: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--version"]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        try process.run()
        guard terminated.wait(timeout: .now() + .seconds(3)) == .success else {
            process.terminate()
            if terminated.wait(timeout: .now() + .seconds(1)) != .success,
               process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                _ = terminated.wait(timeout: .now() + .seconds(1))
            }
            throw VoiceModelInstallerError.runtimeInstallFailed("Runtime version check timed out after 3 seconds.")
        }
        let outData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            throw VoiceModelInstallerError.runtimeInstallFailed(
                String(data: errorData, encoding: .utf8) ?? "Runtime version command failed.")
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        let output = Pipe(); let errors = Pipe(); process.standardOutput = output; process.standardError = errors
        try process.run(); process.waitUntilExit()
        let outData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else { throw VoiceModelInstallerError.runtimeInstallFailed(String(data: errorData, encoding: .utf8) ?? "Runtime command failed.") }
        return String(data: outData, encoding: .utf8) ?? ""
    }
#endif
}

extension VoiceModelInstaller {
    public static func nativeModelURL(modelID: String) throws -> URL {
        let manifest = try NativeVoiceModelBundle.manifest(modelID: modelID)
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("Cortexa/NativeVoiceModels", isDirectory: true)
            .appendingPathComponent(manifest.bundleName, isDirectory: true)
    }

    public func installedNativeModelFileNames() throws -> Set<String> {
        var names: Set<String> = []
        for manifest in NativeVoiceModelBundle.all {
            let directory = try Self.nativeModelURL(modelID: manifest.modelID)
            guard fileManager.fileExists(atPath: directory.path) else { continue }
            do {
                let provenance: VoiceModelArtifactProvenance?
                do {
                    provenance = try VoiceModelArtifactProvenanceStore.read(
                        for: manifest.modelID,
                        runtimeID: "fluidAudio",
                        artifactURL: directory,
                        isDirectory: true,
                        fileManager: fileManager)
                } catch {
                    NSLog("Cortexa native model provenance will be refreshed: %@ (%@)", manifest.modelID, error.localizedDescription)
                    provenance = nil
                }
                if provenance?.repository != manifest.repository
                    || provenance?.revision != manifest.revision {
                    try manifest.validate(at: directory)
                    do {
                        try VoiceModelArtifactProvenanceStore.write(
                            VoiceModelArtifactProvenance(
                                modelID: manifest.modelID,
                                runtimeID: "fluidAudio",
                                repository: manifest.repository,
                                revision: manifest.revision,
                                runtimeVersion: nil),
                            for: directory,
                            isDirectory: true,
                            fileManager: fileManager)
                    } catch {
                        NSLog("Cortexa validated native model has no cached provenance: %@ (%@)", manifest.modelID, error.localizedDescription)
                    }
                } else {
                    try manifest.validateStructure(at: directory)
                }
                names.insert(manifest.bundleName)
            } catch {
                NSLog("Cortexa native model validation failed: %@ (%@)", manifest.modelID, error.localizedDescription)
            }
        }
        return names
    }

    public func installedVoiceModelFileNames() throws -> Set<String> {
        let directory = try BundledWhisperRuntimeInstaller.defaultInstallDirectory(fileManager: fileManager)
            .appendingPathComponent("models", isDirectory: true)
        let whisperFiles: Set<String>
        if fileManager.fileExists(atPath: directory.path) {
            whisperFiles = Set(try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "bin" }.map(\.lastPathComponent))
        } else {
            whisperFiles = []
        }
        return try whisperFiles.union(installedParakeetModelFileNames()).union(installedNativeModelFileNames())
    }

    public func installNativeModel(
        _ descriptor: VoiceModelDescriptor,
        progressHandler: (@Sendable (VoiceModelInstallProgress) -> Void)?
    ) async throws -> URL {
        guard #available(macOS 15, *) else {
            throw VoiceModelInstallerError.runtimeInstallFailed("Native voice models require macOS 15 or later.")
        }
        guard LocalVoiceModelCatalog.nativeModelsAvailable else {
            throw VoiceModelInstallerError.runtimeInstallFailed("Native voice models require an Apple Silicon Mac running macOS 15 or later.")
        }
        let workspaceLease = try VoiceModelDownloadWorkspace.sharedLease(fileManager: fileManager)
        defer { withExtendedLifetime(workspaceLease) {} }
        let manifest = try NativeVoiceModelBundle.manifest(modelID: descriptor.id)
        let destination = try Self.nativeModelURL(modelID: descriptor.id)
        let targetLease = try VoiceModelDownloadWorkspace.targetLease(for: destination, fileManager: fileManager)
        defer { withExtendedLifetime(targetLease) {} }
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".install-" + UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        let client = VoiceModelDownloadClient(fileManager: fileManager)
        var completed: Int64 = 0
        for file in manifest.files {
            try Task.checkCancellation()
            let target = staging.appendingPathComponent(file.path)
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let source = URL(string: "https://huggingface.co/\(manifest.repository)/resolve/\(manifest.revision)/\(file.path)")!
            let previous = completed
            try await client.download(from: source, to: target, expectedDownloadBytes: file.bytes) { progress in
                let received = previous + Int64(Double(file.bytes) * progress.fractionCompleted)
                progressHandler?(VoiceModelInstallProgress(phase: .downloading, fractionCompleted: Double(received) / Double(manifest.expectedBytes), receivedBytes: received, totalBytes: manifest.expectedBytes))
            }
            completed += file.bytes
        }
        try Task.checkCancellation()
        progressHandler?(VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 0, isIndeterminate: true))
        try manifest.validate(at: staging)
        try VoiceModelArtifactProvenanceStore.write(
            VoiceModelArtifactProvenance(
                modelID: manifest.modelID,
                runtimeID: "fluidAudio",
                repository: manifest.repository,
                revision: manifest.revision,
                runtimeVersion: nil),
            for: staging,
            isDirectory: true,
            fileManager: fileManager)
        try Task.checkCancellation()
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }
        progressHandler?(VoiceModelInstallProgress(phase: .finalizing, fractionCompleted: 1))
        return destination
    }

    public func removeNativeModel(_ descriptor: VoiceModelDescriptor) throws {
        try withModelCleanupWorkspace {
            let destination = try Self.nativeModelURL(modelID: descriptor.id)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
        }
    }
}
