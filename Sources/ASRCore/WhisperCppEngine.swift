import Foundation

// Mutable decoding state is confined to stateQueue. Callback slots have their own
// lock so they can be replaced during cancellation without invoking user code under a lock.
public final class WhisperCppEngine: SpeechRecognitionEngine, @unchecked Sendable {
    private enum AudioRetention { case inMemory, externalFile }
    private let callbackLock = NSLock()
    private var _onFailure: ((Error) -> Void)?
    public var onFailure: ((Error) -> Void)? {
        get { callbackLock.withLock { _onFailure } }
        set { callbackLock.withLock { _onFailure = newValue } }
    }
    private var _onDiagnostic: ((String) -> Void)?
    public var onDiagnostic: ((String) -> Void)? {
        get { callbackLock.withLock { _onDiagnostic } }
        set { callbackLock.withLock { _onDiagnostic = newValue } }
    }
    private var _onPartial: ((PartialTranscript) -> Void)?
    public var onPartial: ((PartialTranscript) -> Void)? {
        get { callbackLock.withLock { _onPartial } }
        set { callbackLock.withLock { _onPartial = newValue } }
    }
    private var _onFinalSegment: ((FinalSegment) -> Void)?
    public var onFinalSegment: ((FinalSegment) -> Void)? {
        get { callbackLock.withLock { _onFinalSegment } }
        set { callbackLock.withLock { _onFinalSegment = newValue } }
    }

    private let explicitCLIPath: URL?
    private let stateQueue = DispatchQueue(label: "wispr.asr.whispercpp.state", qos: .userInitiated)
    private let decodeQueue = DispatchQueue(label: "wispr.asr.whispercpp.decode", qos: .userInitiated)

    private var config: ASRConfig?
    private var modelPath: URL?
    private var resolvedCLIPath: URL?
    private var isStreaming = false
    private var streamingSamples: [Float] = []
    private var rollingSamples: BoundedAudioWindow?
    private var totalStreamingSamples = 0
    private var audioRetention: AudioRetention = .inMemory
    private var isDecodingPartial = false
    private var sequence = 0
    private var decodeVersion = 0
    private var sessionGeneration = 0
    private var partialCancellationControl: ASRProcessCancellationControl?

    // Live partials use at most this much audio; standalone sessions also retain audio for stopStreaming().
    private let maxPartialDecodeWindowSamples = 16_000 * 45
    var bufferedAudioSampleCount: Int {
        stateQueue.sync { rollingSamples?.count ?? streamingSamples.count }
    }
    public init(cliPath: URL? = nil) {
        self.explicitCLIPath = cliPath
    }

    public func loadBundledModel(
        fileName: String,
        config: ASRConfig,
        bundle: Bundle = .main,
        appName: String = "WisprLocal"
    ) async throws {
        let runtime = try BundledWhisperRuntimeInstaller.installBundledRuntime(bundle: bundle, appName: appName)
        let modelURL = runtime.modelsDirectoryURL.appendingPathComponent(fileName)
        try await prepare(modelAt: modelURL, config: config)
    }

    public func prepare(modelAt path: URL, config: ASRConfig) async throws {
        let effectiveConfiguration = resolvedConfiguration(config)
        await cancelStreamingAndWait()
        let generation = stateQueue.sync { () -> Int in
            sessionGeneration += 1
            isStreaming = false
            streamingSamples.removeAll(keepingCapacity: false)
            rollingSamples = nil
            totalStreamingSamples = 0
            modelPath = nil
            self.config = nil
            resolvedCLIPath = nil
            return sessionGeneration
        }
        guard FileManager.default.fileExists(atPath: path.path) else {
            guard stateQueue.sync(execute: { sessionGeneration == generation }) else {
                throw CancellationError()
            }
            throw ASREngineError.backendUnavailable("Model file missing at \(path.path)")
        }

        var resolved = WhisperCLIExecutor.resolveCLIPath(explicitPath: explicitCLIPath, modelPath: path)

        if resolved == nil {
            if let installed = try? BundledWhisperRuntimeInstaller.installBundledRuntime() {
                resolved = WhisperCLIExecutor.resolveCLIPath(explicitPath: installed.cliURL, modelPath: path)
            }
        }
        guard let cliPath = resolved else {
            guard stateQueue.sync(execute: { sessionGeneration == generation }) else {
                throw CancellationError()
            }
            throw ASREngineError.backendUnavailable(
                "whisper-cli not found. Bundle Runtime/whisper-cli + Runtime/models or set WHISPER_CLI_PATH."
            )
        }

        try Task.checkCancellation()
        let installed = stateQueue.sync { () -> Bool in
            guard sessionGeneration == generation else { return false }
            self.modelPath = path
            self.config = effectiveConfiguration
            self.resolvedCLIPath = cliPath
            return true
        }
        guard installed else { throw CancellationError() }

        emitDebug("engine.prepare cli=\(cliPath.lastPathComponent) model=\(path.lastPathComponent) latency=\(config.latencyProfile.rawValue)")
        // CLI-backed adapters create and release their native model context per process.
        // There is no persistent inference context to warm during preparation.
        guard stateQueue.sync(execute: { sessionGeneration == generation }) else {
            throw CancellationError()
        }
    }

    public func startStreaming() throws {
        try beginStreaming(retention: .inMemory)
    }

    public func startStreamingForFileTranscription() throws {
        try beginStreaming(retention: .externalFile)
    }

    private func beginStreaming(retention: AudioRetention) throws {
        let didStart = stateQueue.sync { () -> Bool in
            guard modelPath != nil, config != nil, resolvedCLIPath != nil else { return false }
            guard !isStreaming else { return false }
            guard !isDecodingPartial else { return false }
            isStreaming = true
            sessionGeneration += 1
            streamingSamples.removeAll(keepingCapacity: false)
            audioRetention = retention
            totalStreamingSamples = 0
            rollingSamples = retention == .externalFile
                ? BoundedAudioWindow(capacity: maxPartialDecodeWindowSamples) : nil
            isDecodingPartial = false
            sequence = 0
            decodeVersion = 0
            return true
        }

        if !didStart {
            if stateQueue.sync(execute: { modelPath == nil || config == nil || resolvedCLIPath == nil }) {
                throw ASREngineError.modelNotLoaded
            }
            let isRunning = stateQueue.sync { isStreaming }
            throw isRunning ? ASREngineError.engineAlreadyRunning : ASREngineError.engineBusy
        }

        emitDebug("engine.startStreaming")
    }

    public func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {
        guard frameCount > 0 else {
            throw ASREngineError.invalidAudioBuffer
        }

        let schedule = stateQueue.sync { () -> (samples: [Float], version: Int, generation: Int, maximumDuration: Int)? in
            guard isStreaming else { return nil }

            let maximumDurationSeconds = config?.maximumRecordingDurationSeconds ?? 600
            let maximumSamples = 16_000 * maximumDurationSeconds
            guard frameCount <= maximumSamples - totalStreamingSamples else {
                isStreaming = false
                return ([], -2, sessionGeneration, maximumDurationSeconds)
            }

            totalStreamingSamples += frameCount
            let incoming = UnsafeBufferPointer(start: buffer, count: frameCount)
            if audioRetention == .inMemory {
                streamingSamples.append(contentsOf: incoming)
            } else {
                rollingSamples?.append(incoming)
            }

            let partialThreshold = minimumSamplesForPartial(for: config)
            guard totalStreamingSamples >= partialThreshold,
                  !isDecodingPartial else {
                return ([], -1, sessionGeneration, maximumDurationSeconds)
            }

            isDecodingPartial = true
            decodeVersion += 1
            if audioRetention == .externalFile, let rollingSamples {
                return (rollingSamples.snapshot(), decodeVersion, sessionGeneration, maximumDurationSeconds)
            }
            if streamingSamples.count > maxPartialDecodeWindowSamples {
                let partialSlice = streamingSamples.suffix(maxPartialDecodeWindowSamples)
                return (Array(partialSlice), decodeVersion, sessionGeneration, maximumDurationSeconds)
            }
            return (streamingSamples, decodeVersion, sessionGeneration, maximumDurationSeconds)
        }

        guard let schedule else {
            throw ASREngineError.engineNotRunning
        }

        if schedule.version == -2 {
            throw ASREngineError.recordingDurationExceeded(seconds: schedule.maximumDuration)
        }
        guard schedule.version >= 0 else { return }

        decodeQueue.async { [weak self] in
            self?.runPartialDecode(samples: schedule.samples, version: schedule.version, generation: schedule.generation)
        }
    }

    public func stopStreaming() async throws -> FinalTranscript {
        let snapshot: ([Float], ASRConfig, URL, URL, Int) = try stateQueue.sync {
            guard isStreaming,
                  let config,
                  let modelPath,
                  let cliPath = resolvedCLIPath else {
                throw ASREngineError.engineNotRunning
            }
            guard audioRetention == .inMemory else { throw ASREngineError.fileTranscriptionRequired }

            isStreaming = false
            return (streamingSamples, config, modelPath, cliPath, sessionGeneration)
        }

        let finalConfig = finalTranscriptionConfiguration(for: snapshot.1)
        let final = try await transcribeAsync(
            samples: snapshot.0,
            config: finalConfig,
            modelPath: snapshot.2,
            cliPath: snapshot.3
        )
        guard stateQueue.sync(execute: { sessionGeneration == snapshot.4 }) else {
            throw CancellationError()
        }
        for segment in final.segments {
            onFinalSegment?(segment)
        }
        return final
    }

    public func finishStreamingForFileTranscription() async throws {
        let didFinish = stateQueue.sync { () -> Bool in
            guard isStreaming else { return false }
            isStreaming = false
            sessionGeneration += 1
            streamingSamples.removeAll(keepingCapacity: false)
            rollingSamples = nil
            totalStreamingSamples = 0
            isDecodingPartial = false
            decodeVersion += 1
            return true
        }
        guard didFinish else { throw ASREngineError.engineNotRunning }
        await withCheckedContinuation { continuation in
            decodeQueue.async { continuation.resume() }
        }
    }

    public func cancelStreamingAndWait() async {
        cancelStreaming()
        await withCheckedContinuation { continuation in
            decodeQueue.async { continuation.resume() }
        }
    }

    public func resetStreaming() {
        let cancellationControl = stateQueue.sync { () -> ASRProcessCancellationControl? in
            isStreaming = false
            sessionGeneration += 1
            streamingSamples.removeAll(keepingCapacity: false)
            rollingSamples = nil
            totalStreamingSamples = 0
            sequence = 0
            decodeVersion += 1
            return partialCancellationControl
        }
        cancellationControl?.cancel()
        emitDebug("engine.resetStreaming")
    }

    public func cancelStreaming() {
        resetStreaming()
    }

    public func releaseResources() {
        let cancellationControl = stateQueue.sync { () -> ASRProcessCancellationControl? in
            isStreaming = false
            sessionGeneration += 1
            streamingSamples.removeAll(keepingCapacity: false)
            rollingSamples = nil
            totalStreamingSamples = 0
            sequence = 0
            decodeVersion += 1
            modelPath = nil
            config = nil
            resolvedCLIPath = nil
            return partialCancellationControl
        }
        cancellationControl?.cancel()
        emitDebug("engine.releaseResources")
    }

    public func transcribeFile(url: URL) async throws -> FinalTranscript {
        guard let config = stateQueue.sync(execute: { self.config }) else {
            throw ASREngineError.modelNotLoaded
        }
        return try await transcribeFile(url: url, configuration: config)
    }

    public func finalTranscriptionConfiguration(for configuration: ASRConfig) -> ASRConfig {
        let currentOptions = configuration.whisperDecodingOptions
            ?? WhisperDecodingOptions.defaults(for: configuration.latencyProfile)
        return ASRConfig(
            languageHint: configuration.languageHint,
            initialPrompt: configuration.initialPrompt,
            translationMode: configuration.translationMode,
            modelID: configuration.modelID,
            maximumRecordingDurationSeconds: configuration.maximumRecordingDurationSeconds,
            latencyProfile: .quality,
            whisperDecodingOptions: currentOptions.finalizationOptions(for: configuration.latencyProfile))
    }

    public func transcribeFile(
        url: URL,
        configuration: ASRConfig
    ) async throws -> FinalTranscript {
        let effectiveConfiguration = resolvedConfiguration(configuration)
        let snapshot = stateQueue.sync { () -> (ASRConfig, URL, URL, Int)? in
            guard let config, config.modelID == effectiveConfiguration.modelID,
                  let modelPath, let cliPath = resolvedCLIPath
            else { return nil }
            return (effectiveConfiguration, modelPath, cliPath, sessionGeneration)
        }
        guard let snapshot else {
            throw ASREngineError.modelNotLoaded
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "WhisperCppEngine", code: 2001, userInfo: [NSLocalizedDescriptionKey: "Audio file does not exist"]) 
        }

        let transcript = try await transcribeWavFileAsync(
            wavURL: url,
            config: snapshot.0,
            modelPath: snapshot.1,
            cliPath: snapshot.2
        )

        guard stateQueue.sync(execute: { sessionGeneration == snapshot.3 }) else {
            throw CancellationError()
        }

        emitDebug("engine.transcribeFile path=\(url.lastPathComponent) textLength=\(transcript.text.count)")

        for segment in transcript.segments {
            onFinalSegment?(segment)
        }

        return transcript
    }

    private func runPartialDecode(samples: [Float], version: Int, generation: Int) {
        let cancellationControl = ASRProcessCancellationControl()
        let admitted = stateQueue.sync { () -> Bool in
            guard isStreaming, sessionGeneration == generation, decodeVersion == version else {
                return false
            }
            partialCancellationControl = cancellationControl
            return true
        }
        guard admitted else { return }

        defer {
            stateQueue.sync {
                guard partialCancellationControl === cancellationControl else { return }
                partialCancellationControl = nil
                self.isDecodingPartial = false
            }
        }

        let snapshot = stateQueue.sync { () -> (ASRConfig, URL, URL)? in
            guard isStreaming, sessionGeneration == generation,
                  let config, let modelPath, let cliPath = resolvedCLIPath else { return nil }
            return (config, modelPath, cliPath)
        }
        guard let snapshot else {
            return
        }

        do {
            let partial = try transcribe(
                samples: samples,
                config: snapshot.0,
                modelPath: snapshot.1,
                cliPath: snapshot.2,
                cancellationControl: cancellationControl)

            let update = stateQueue.sync { () -> (shouldPublish: Bool, sequence: Int) in
                guard isStreaming, sessionGeneration == generation, version == decodeVersion else {
                    return (false, sequence)
                }
                sequence += 1
                return (true, sequence)
            }

            guard update.shouldPublish else { return }
            onPartial?(PartialTranscript(text: partial.text, sequenceNumber: update.sequence))
        } catch {
            let isCurrent = stateQueue.sync { isStreaming && sessionGeneration == generation && version == decodeVersion }
            if isCurrent { onFailure?(error) }
        }
    }

    private func transcribe(
        samples: [Float],
        config: ASRConfig,
        modelPath: URL,
        cliPath: URL,
        cancellationControl: ASRProcessCancellationControl
    ) throws -> FinalTranscript {
        let tempDir = try makeTempDirectory(prefix: "wispr_stream")
        let wavURL = tempDir.appendingPathComponent("input.wav")
        try WAVWriter.writePCMFloat32Mono16k(samples, to: wavURL)

        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        return try transcribeWavFile(
            wavURL: wavURL,
            config: config,
            modelPath: modelPath,
            cliPath: cliPath,
            cancellationControl: cancellationControl)
    }

    private func transcribeAsync(
        samples: [Float],
        config: ASRConfig,
        modelPath: URL,
        cliPath: URL
    ) async throws -> FinalTranscript {
        let tempDir = try makeTempDirectory(prefix: "wispr_stream")
        let wavURL = tempDir.appendingPathComponent("input.wav")
        try WAVWriter.writePCMFloat32Mono16k(samples, to: wavURL)

        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        return try await transcribeWavFileAsync(
            wavURL: wavURL,
            config: config,
            modelPath: modelPath,
            cliPath: cliPath)
    }

    private func transcribeWavFile(
        wavURL: URL,
        config: ASRConfig,
        modelPath: URL,
        cliPath: URL,
        cancellationControl: ASRProcessCancellationControl
    ) throws -> FinalTranscript {
        let tempDir = try makeTempDirectory(prefix: "wispr_decode")
        let outputBase = tempDir.appendingPathComponent("result")

        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let decodingOptions = config.whisperDecodingOptions
            ?? WhisperDecodingOptions.defaults(for: config.latencyProfile)
        let threads = max(1, decodingOptions.threadCount > 0 ? decodingOptions.threadCount : ProcessInfo.processInfo.activeProcessorCount - 1)
        let beam = max(1, decodingOptions.beamSize)

        emitDebug("engine.transcribeWav model=\(modelPath.lastPathComponent) wav=\(wavURL.lastPathComponent) threads=\(threads) beam=\(beam) translation=\(config.translationMode.rawValue)")

        let jsonURL = try WhisperCLIExecutor.run(
            cliPath: cliPath,
            modelPath: modelPath,
            inputWav: wavURL,
            languageHint: config.languageHint,
            initialPrompt: config.initialPrompt,
            translationMode: config.translationMode,
            threads: threads,
            beamSize: beam,
            outputBase: outputBase,
            debugLog: { [weak self] message in
                self?.emitDebug(message)
            },
            cancellationControl: cancellationControl
        )

        guard FileManager.default.fileExists(atPath: jsonURL.path) else {
            throw NSError(domain: "WhisperCppEngine", code: 3001, userInfo: [NSLocalizedDescriptionKey: "whisper-cli produced no JSON output"]) 
        }

        return try WhisperCLIParser.parseResult(at: jsonURL)
    }

    private func transcribeWavFileAsync(
        wavURL: URL,
        config: ASRConfig,
        modelPath: URL,
        cliPath: URL
    ) async throws -> FinalTranscript {
        let tempDir = try makeTempDirectory(prefix: "wispr_decode")
        let outputBase = tempDir.appendingPathComponent("result")

        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let decodingOptions = config.whisperDecodingOptions
            ?? WhisperDecodingOptions.defaults(for: config.latencyProfile)
        let threads = max(1, decodingOptions.threadCount > 0 ? decodingOptions.threadCount : ProcessInfo.processInfo.activeProcessorCount - 1)
        let beam = max(1, decodingOptions.beamSize)

        emitDebug("engine.transcribeWav model=\(modelPath.lastPathComponent) wav=\(wavURL.lastPathComponent) threads=\(threads) beam=\(beam) translation=\(config.translationMode.rawValue)")

        let jsonURL = try await WhisperCLIExecutor.runAsync(
            cliPath: cliPath,
            modelPath: modelPath,
            inputWav: wavURL,
            languageHint: config.languageHint,
            initialPrompt: config.initialPrompt,
            translationMode: config.translationMode,
            threads: threads,
            beamSize: beam,
            outputBase: outputBase,
            timeout: 90,
            debugLog: { [weak self] message in
                self?.emitDebug(message)
            })

        guard FileManager.default.fileExists(atPath: jsonURL.path) else {
            throw NSError(domain: "WhisperCppEngine", code: 3001, userInfo: [NSLocalizedDescriptionKey: "whisper-cli produced no JSON output"])
        }

        return try WhisperCLIParser.parseResult(at: jsonURL)
    }

    private func emitDebug(_ message: String) {
        onDiagnostic?("[WhisperCpp] \(message)")
    }

    private func minimumSamplesForPartial(for config: ASRConfig?) -> Int {
        guard let config else {
            return 16_000
        }
        let chunkMilliseconds = max(
            160,
            (config.whisperDecodingOptions
                ?? WhisperDecodingOptions.defaults(for: config.latencyProfile)).chunkMilliseconds)
        return max(16_000, Int((Double(chunkMilliseconds) / 1000.0) * 16_000.0))
    }

    private func resolvedConfiguration(_ config: ASRConfig) -> ASRConfig {
        guard config.whisperDecodingOptions == nil else { return config }
        return config.replacingWhisperDecodingOptions(
            WhisperDecodingOptions.defaults(for: config.latencyProfile))
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
