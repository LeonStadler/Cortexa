#if os(macOS)
import Foundation

/// CLI-backed NeMo adapter. It does not emit live partials, but supports live capture,
/// persisted-file transcription, recording limits, cancellation generations and release.
public final class NemoSpeechEngine: SpeechRecognitionEngine, @unchecked Sendable {
    private var failureCallback: ((Error) -> Void)?
    private var diagnosticCallback: ((String) -> Void)?
    private var partialCallback: ((PartialTranscript) -> Void)?
    private var finalCallback: ((FinalSegment) -> Void)?
    public var onFailure: ((Error) -> Void)? {
        get { withLock { failureCallback } }
        set { withLock { failureCallback = newValue } }
    }
    public var onDiagnostic: ((String) -> Void)? {
        get { withLock { diagnosticCallback } }
        set { withLock { diagnosticCallback = newValue } }
    }
    public var onPartial: ((PartialTranscript) -> Void)? {
        get { withLock { partialCallback } }
        set { withLock { partialCallback = newValue } }
    }
    public var onFinalSegment: ((FinalSegment) -> Void)? {
        get { withLock { finalCallback } }
        set { withLock { finalCallback = newValue } }
    }

    private let explicitCLIPath: URL?
    private let lock = NSLock()
    private var config: ASRConfig?
    private var modelPath: URL?
    private var cliPath: URL?
    private var isStreaming = false
    private var storesStreamingAudio = true
    private var streamingSamples: [Float] = []
    private var totalStreamingSamples = 0
    private var generation: UInt64 = 0

    var bufferedAudioSampleCount: Int {
        withLock { streamingSamples.count }
    }

    public init(cliPath: URL? = nil) {
        explicitCLIPath = cliPath
    }

    public func prepare(modelAt path: URL, config: ASRConfig) async throws {
        try Task.checkCancellation()
        let preparationGeneration = withLock { () -> UInt64 in
            generation &+= 1
            isStreaming = false
            storesStreamingAudio = true
            streamingSamples.removeAll(keepingCapacity: false)
            totalStreamingSamples = 0
            self.config = nil
            modelPath = nil
            cliPath = nil
            return generation
        }
        guard FileManager.default.fileExists(atPath: path.path) else {
            try checkPreparationGeneration(preparationGeneration)
            throw ASREngineError.backendUnavailable("NeMo-Speech model file missing at \(path.path)")
        }
        guard let resolvedCLI = explicitCLIPath ?? VoiceModelInstaller.resolveNemoSpeechCLI(),
              FileManager.default.isExecutableFile(atPath: resolvedCLI.path) else {
            try checkPreparationGeneration(preparationGeneration)
            throw ASREngineError.backendUnavailable("NVIDIA NeMo-Speech CLI is missing.")
        }
        try Task.checkCancellation()
        let didInstallConfiguration = withLock { () -> Bool in
            guard generation == preparationGeneration else { return false }
            self.config = config
            modelPath = path
            cliPath = resolvedCLI
            return true
        }
        guard didInstallConfiguration else { throw CancellationError() }
        onDiagnostic?("[NeMoSpeech] prepared model=\(path.lastPathComponent)")
    }

    private func checkPreparationGeneration(_ expectedGeneration: UInt64) throws {
        try Task.checkCancellation()
        guard withLock({ generation == expectedGeneration }) else { throw CancellationError() }
    }

    public func startStreaming() throws {
        try beginStreaming(storesAudio: true)
    }

    public func startStreamingForFileTranscription() throws {
        try beginStreaming(storesAudio: false)
    }

    private func beginStreaming(storesAudio: Bool) throws {
        let started = withLock { () -> Bool in
            guard config != nil, modelPath != nil, cliPath != nil, !isStreaming else { return false }
            generation &+= 1
            isStreaming = true
            storesStreamingAudio = storesAudio
            streamingSamples.removeAll(keepingCapacity: false)
            totalStreamingSamples = 0
            return true
        }
        guard started else {
            if withLock({ config == nil || modelPath == nil || cliPath == nil }) {
                throw ASREngineError.modelNotLoaded
            }
            throw ASREngineError.engineAlreadyRunning
        }
    }

    public func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {
        guard frameCount > 0 else { throw ASREngineError.invalidAudioBuffer }
        let failure = withLock { () -> ASREngineError? in
            guard isStreaming, let config else { return .engineNotRunning }
            let maximumDuration = config.maximumRecordingDurationSeconds ?? 600
            let maximumSamples = 16_000 * maximumDuration
            guard frameCount <= maximumSamples - totalStreamingSamples else {
                isStreaming = false
                return .recordingDurationExceeded(seconds: maximumDuration)
            }
            totalStreamingSamples += frameCount
            if storesStreamingAudio {
                streamingSamples.append(contentsOf: UnsafeBufferPointer(start: buffer, count: frameCount))
            }
            return nil
        }
        if let failure { throw failure }
    }

    public func stopStreaming() async throws -> FinalTranscript {
        let snapshot = try withLock { () -> ([Float], ASRConfig, URL, UInt64) in
            guard isStreaming, storesStreamingAudio,
                  let config, let modelPath else {
                if isStreaming { throw ASREngineError.fileTranscriptionRequired }
                throw ASREngineError.engineNotRunning
            }
            isStreaming = false
            return (streamingSamples, config, modelPath, generation)
        }
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nemo-stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let audioURL = temporaryDirectory.appendingPathComponent("input.wav")
        try WAVWriter.writePCMFloat32Mono16k(snapshot.0, to: audioURL)
        let result = try await transcribeFile(url: audioURL, configuration: snapshot.1)
        guard withLock({ generation == snapshot.3 }) else { throw CancellationError() }
        return result
    }

    public func finishStreamingForFileTranscription() async throws {
        let finished = withLock { () -> Bool in
            guard isStreaming, !storesStreamingAudio else { return false }
            isStreaming = false
            generation &+= 1
            streamingSamples.removeAll(keepingCapacity: false)
            totalStreamingSamples = 0
            return true
        }
        guard finished else { throw ASREngineError.engineNotRunning }
    }

    public func resetStreaming() {
        withLock {
            isStreaming = false
            generation &+= 1
            streamingSamples.removeAll(keepingCapacity: false)
            totalStreamingSamples = 0
        }
    }

    public func cancelStreaming() {
        resetStreaming()
    }

    /// NeMo does not run live partial inference, so clearing the streaming capture state drains it immediately.
    public func cancelStreamingAndWait() async {
        cancelStreaming()
    }

    public func releaseResources() {
        withLock {
            isStreaming = false
            generation &+= 1
            streamingSamples.removeAll(keepingCapacity: false)
            totalStreamingSamples = 0
            config = nil
            modelPath = nil
            cliPath = nil
        }
        onDiagnostic?("[NeMoSpeech] released resources")
    }

    public func transcribeFile(url: URL) async throws -> FinalTranscript {
        guard let config = withLock({ self.config }) else { throw ASREngineError.modelNotLoaded }
        return try await transcribeFile(url: url, configuration: config)
    }

    public func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        let snapshot = try withLock { () -> (URL, URL, UInt64) in
            guard let config, config.modelID == configuration.modelID,
                  let modelPath, let cliPath else {
                throw ASREngineError.modelNotLoaded
            }
            return (modelPath, cliPath, generation)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ASREngineError.backendUnavailable("NeMo-Speech audio file missing at \(url.path)")
        }
        let cancellationControl = ASRProcessCancellationControl()
        let transcript = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await Task.detached(priority: .userInitiated) {
                try Self.runTranscription(
                    audioURL: url,
                    modelURL: snapshot.0,
                    cliURL: snapshot.1,
                    configuration: configuration,
                    cancellationControl: cancellationControl)
            }.value
        } onCancel: {
            cancellationControl.cancel()
        }
        try Task.checkCancellation()
        guard withLock({ generation == snapshot.2 }) else { throw CancellationError() }
        for segment in transcript.segments { onFinalSegment?(segment) }
        return transcript
    }

    private static func runTranscription(
        audioURL: URL,
        modelURL: URL,
        cliURL: URL,
        configuration: ASRConfig,
        cancellationControl: ASRProcessCancellationControl
    ) throws -> FinalTranscript {
        try cancellationControl.throwIfCancelled()
        NemoRuntimeAccess.lock.lock()
        defer { NemoRuntimeAccess.lock.unlock() }
        let process = Process()
        process.executableURL = cliURL
        process.arguments = [
            "transcribe", audioURL.path,
            "--model", modelURL.path,
            "--language", configuration.languageHint ?? "auto",
            "--json"
        ]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let terminationSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminationSemaphore.signal() }
        guard cancellationControl.prepare(process: process, terminationSemaphore: terminationSemaphore) else {
            throw CancellationError()
        }
        try process.run()
        cancellationControl.processDidStart()
        let output = readPipe(stdout.fileHandleForReading)
        process.waitUntilExit()
        let stdoutData = output.value
        try cancellationControl.throwIfCancelled()
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "NemoSpeech",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "nemo-speech transcribe failed (exit \(process.terminationStatus))"])
        }
        let root = try JSONSerialization.jsonObject(with: stdoutData) as? [String: Any] ?? [:]
        let segments = (root["segments"] as? [[String: Any]] ?? []).compactMap { item -> FinalSegment? in
            guard let text = item["text"] as? String else { return nil }
            return FinalSegment(
                text: text,
                startTime: item["start"] as? Double ?? 0,
                endTime: item["end"] as? Double ?? 0)
        }
        return FinalTranscript(
            text: root["text"] as? String ?? "",
            segments: segments,
            language: root["language"] as? String)
    }

    private static func readPipe(_ handle: FileHandle) -> DispatchSemaphoreResultData {
        let result = DispatchSemaphoreResultData()
        DispatchQueue.global(qos: .userInitiated).async {
            result.store(handle.readDataToEndOfFile())
        }
        return result
    }

    private func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }
}

private final class DispatchSemaphoreResultData: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var storedData = Data()

    var value: Data {
        semaphore.wait()
        lock.lock()
        defer { lock.unlock() }
        return storedData
    }

    func store(_ data: Data) {
        lock.lock()
        storedData = data
        lock.unlock()
        semaphore.signal()
    }
}
#endif
