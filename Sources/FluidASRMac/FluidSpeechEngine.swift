#if os(macOS)
import ASRCore
import FluidAudio
import Foundation

func makeStreamingWindowUpdate(
    words: [WordTiming], committed: [WordTiming], baseTime: TimeInterval
) -> (committed: [WordTiming], mutable: [WordTiming], offset: Int) {
    let boundary = baseTime + 12
    let lastStableWord = words.last { $0.endTime > baseTime && $0.endTime <= boundary }
    let newBoundary = lastStableWord?.endTime ?? boundary
    let newlyCommitted = words.filter { word in
        // The next window may emit the previously committed final token at time zero again.
        let repeatsBoundaryWord = word.startTime <= baseTime + 0.05 && committed.last?.word == word.word
        return word.endTime > baseTime && word.endTime <= newBoundary && !repeatsBoundaryWord
    }
    return (committed + newlyCommitted, words.filter { $0.endTime > newBoundary }, Int(newBoundary * 16_000))
}

public final class FluidSpeechEngine: SpeechRecognitionEngine, @unchecked Sendable {
    public var onPartial: ((PartialTranscript) -> Void)? {
        get { locked { partialHandler } }
        set { locked { partialHandler = newValue } }
    }
    public var onFinalSegment: ((FinalSegment) -> Void)? {
        get { locked { finalHandler } }
        set { locked { finalHandler = newValue } }
    }
    public var onFailure: ((Error) -> Void)? {
        get { locked { failureHandler } }
        set { locked { failureHandler = newValue } }
    }
    public var onDiagnostic: ((String) -> Void)? {
        get { locked { diagnosticHandler } }
        set { locked { diagnosticHandler = newValue } }
    }
    private let lock = NSLock()
    private let callbackQueue = DispatchQueue(label: "cortexa.fluid-asr.callbacks")
    private let callbackQueueKey = DispatchSpecificKey<Bool>()
    private var partialHandler: ((PartialTranscript) -> Void)?
    private var failureHandler: ((Error) -> Void)?
    private var finalHandler: ((FinalSegment) -> Void)?
    private var diagnosticHandler: ((String) -> Void)?
    private var manager: AsrManager?
    private var audio = FluidStreamingAudioBuffer(retention: .fullRecording)
    private var generation: UInt64 = 0
    private var running = false
    private var decoding = false
    private var committed: [WordTiming] = []
    private var language: Language?
    private var config: ASRCore.ASRConfig?
    private var sequence = 0
    private var partialTask: Task<Void, Never>?

    public init() {
        callbackQueue.setSpecific(key: callbackQueueKey, value: true)
    }

    public func prepare(modelAt path: URL, config: ASRCore.ASRConfig) async throws {
        let preparation = locked { () -> (generation: UInt64, pending: Task<Void, Never>?) in
            generation &+= 1
            running = false
            audio = FluidStreamingAudioBuffer(retention: .fullRecording)
            committed = []
            manager = nil
            language = nil
            self.config = nil
            partialTask?.cancel()
            return (generation, partialTask)
        }
        await drainCallbacks()
        await preparation.pending?.value
        guard locked({ generation == preparation.generation }) else {
            throw CancellationError()
        }

        let version: AsrModelVersion
        switch config.modelID {
        case "fermion.phonon2": version = .phonon2
        case "moondream.parakeet-redux": version = .redux
        default: throw ASREngineError.unsupportedModel(config.modelID)
        }
        let loaded: AsrManager
        do {
            let models = try AsrModels.loadLocal(from: path, version: version)
            loaded = AsrManager(models: models)
        } catch {
            guard locked({ generation == preparation.generation }) else { throw CancellationError() }
            throw error
        }
        let selectedLanguage = config.languageHint.flatMap(Language.init(rawValue:))
        guard locked({ generation == preparation.generation }) else { throw CancellationError() }
        var state = try TdtDecoderState()
        do {
            _ = try await loaded.transcribe(
                [Float](repeating: 0, count: 16_000), decoderState: &state, language: selectedLanguage)
        } catch {
            guard locked({ generation == preparation.generation }) else { throw CancellationError() }
            throw error
        }
        try Task.checkCancellation()
        let installed = locked { () -> Bool in
            guard generation == preparation.generation else { return false }
            manager = loaded
            language = selectedLanguage
            self.config = config
            return true
        }
        guard installed else {
            throw CancellationError()
        }
        onDiagnostic?("FluidAudio model prepared: \(config.modelID)")
    }

    public func startStreaming() throws {
        try beginStreaming(retention: .fullRecording)
    }

    public func startStreamingForFileTranscription() throws {
        try beginStreaming(retention: .externalFile)
    }

    private func beginStreaming(retention: FluidStreamingAudioBuffer.Retention) throws {
        try locked {
            guard manager != nil else { throw ASREngineError.modelNotLoaded }
            guard !running else { throw ASREngineError.engineAlreadyRunning }
            generation &+= 1
            running = true
            audio = FluidStreamingAudioBuffer(retention: retention)
            committed = []; sequence = 0
        }
    }

    public func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {
        guard frameCount > 0 else { throw ASREngineError.invalidAudioBuffer }
        let shouldDecode = try locked {
            guard running else { throw ASREngineError.engineNotRunning }
            do {
                try audio.append(UnsafeBufferPointer(start: buffer, count: frameCount))
            } catch {
                running = false
                throw error
            }
            return !decoding && audio.shouldDecode
        }
        if shouldDecode { schedulePartial() }
    }

    private func schedulePartial() {
        locked {
            guard running, !decoding, let manager else { return }
            decoding = true
            let window = audio.nextWindow()
            let snapshot = (manager, window.samples, generation, window.offset, language)
            partialTask = Task.detached { [self] in
                await decodePartial(snapshot)
            }
        }
    }

    private func decodePartial(_ snapshot: (AsrManager, [Float], UInt64, Int, Language?)) async {
            var failed = false
            do {
                var state = try TdtDecoderState()
                let result = try await snapshot.0.transcribe(snapshot.1, decoderState: &state, language: snapshot.4)
                let partial = try locked { () throws -> PartialTranscript? in
                    guard running, generation == snapshot.2 else { return nil }
                    let baseTime = Double(snapshot.3) / 16_000
                    let words = buildWordTimings(from: result.tokenTimings ?? []).map {
                        WordTiming(word: $0.word, startTime: $0.startTime + baseTime,
                            endTime: $0.endTime + baseTime)
                    }
                    let mutableWords: [WordTiming]
                    if snapshot.1.count == 240_000 {
                        let update = makeStreamingWindowUpdate(
                            words: words, committed: committed, baseTime: baseTime)
                        try audio.advance(to: update.offset)
                        committed = update.committed
                        mutableWords = update.mutable
                    } else {
                        mutableWords = words
                    }
                    let text = (committed.map(\.word) + mutableWords.map(\.word)).joined(separator: " ")
                    sequence += 1
                    return PartialTranscript(text: text, sequenceNumber: sequence)
                }
                if let partial {
                    enqueuePartial(partial, generation: snapshot.2)
                }
            } catch {
                failed = true
                enqueueFailure(error, generation: snapshot.2)
            }
            let shouldScheduleNext = locked {
                decoding = false
                guard running && audio.shouldDecode else { return false }
                // A reset invalidates callbacks but cannot preempt native inference. Drain that
                // decode before starting work from the newer stream generation.
                guard generation == snapshot.2 else { return true }
                return !failed
            }
            if shouldScheduleNext { schedulePartial() }
    }

    public func stopStreaming() async throws -> FinalTranscript {
        let snapshot = try locked { () -> (AsrManager, [Float], UInt64, Language?) in
            guard running, let manager else { throw ASREngineError.engineNotRunning }
            guard !audio.requiresFileTranscription else { throw ASREngineError.fileTranscriptionRequired }
            running = false
            return (manager, audio.samples, generation, language)
        }
        let pending = locked { partialTask }
        await pending?.value
        await drainCallbacks()
        guard locked({ generation == snapshot.2 }) else { throw CancellationError() }
        var state = try TdtDecoderState()
        let result = try await snapshot.0.transcribe(snapshot.1, decoderState: &state, language: snapshot.3)
        guard locked({ generation == snapshot.2 }) else { throw CancellationError() }
        return transcript(result)
    }

    public func finishStreamingForFileTranscription() async throws {
        let pending = try locked { () throws -> Task<Void, Never>? in
            guard running else { throw ASREngineError.engineNotRunning }
            generation &+= 1
            running = false
            audio = FluidStreamingAudioBuffer(retention: .fullRecording)
            committed = []
            decoding = false
            return partialTask
        }
        pending?.cancel()
        await pending?.value
        await drainCallbacks()
    }

    public func resetStreaming() {
        let pending = locked { () -> Task<Void, Never>? in
            generation &+= 1
            running = false
            audio = FluidStreamingAudioBuffer(retention: .fullRecording)
            committed = []
            return partialTask
        }
        pending?.cancel()
        // Generation invalidation suppresses queued callbacks. The asynchronous
        // cancellation path joins the callback queue when a drain is required.
    }

    public func cancelStreaming() {
        resetStreaming()
    }

    public func cancelStreamingAndWait() async {
        let pending = locked { () -> Task<Void, Never>? in
            generation &+= 1
            running = false
            audio = FluidStreamingAudioBuffer(retention: .fullRecording)
            committed = []
            let pending = partialTask
            partialTask = nil
            return pending
        }
        pending?.cancel()
        await pending?.value
        await drainCallbacks()
    }

    public func releaseResources() {
        let pending = locked { () -> Task<Void, Never>? in
            generation &+= 1
            running = false
            audio = FluidStreamingAudioBuffer(retention: .fullRecording)
            committed = []
            manager = nil
            language = nil
            config = nil
            return partialTask
        }
        pending?.cancel()
        // Resource release must not synchronously wait for a callback queue.
    }

    public func transcribeFile(url: URL) async throws -> FinalTranscript {
        guard let config = locked({ self.config }) else { throw ASREngineError.modelNotLoaded }
        return try await transcribeFile(url: url, configuration: config)
    }

    public func transcribeFile(
        url: URL,
        configuration: ASRCore.ASRConfig
    ) async throws -> FinalTranscript {
        let snapshot = try locked { () throws -> (AsrManager, Language?, UInt64) in
            guard let manager,
                  let storedConfig = config,
                  storedConfig.modelID == configuration.modelID
            else { throw ASREngineError.modelNotLoaded }
            return (manager, language, generation)
        }
        var state = try TdtDecoderState()
        let result = try await snapshot.0.transcribe(url, decoderState: &state, language: snapshot.1)
        guard locked({ generation == snapshot.2 && manager != nil }) else {
            throw CancellationError()
        }
        return transcript(result)
    }

    private func transcript(_ result: ASRResult) -> FinalTranscript {
        let segments = buildWordTimings(from: result.tokenTimings ?? []).map {
            FinalSegment(text: $0.word, startTime: $0.startTime, endTime: $0.endTime)
        }
        return FinalTranscript(text: result.text, segments: segments, language: locked({ language?.rawValue }))
    }

    private func enqueuePartial(_ partial: PartialTranscript, generation expectedGeneration: UInt64) {
        callbackQueue.async { [weak self] in
            guard let self else { return }
            let handler = self.locked { () -> ((PartialTranscript) -> Void)? in
                guard self.generation == expectedGeneration else { return nil }
                return self.partialHandler
            }
            handler?(partial)
        }
    }

    private func enqueueFailure(_ error: Error, generation expectedGeneration: UInt64) {
        callbackQueue.async { [weak self] in
            guard let self else { return }
            let handler = self.locked { () -> ((Error) -> Void)? in
                guard self.running, self.generation == expectedGeneration else { return nil }
                return self.failureHandler
            }
            handler?(error)
        }
    }

    private func drainCallbacks() async {
        guard DispatchQueue.getSpecific(key: callbackQueueKey) == nil else { return }
        await withCheckedContinuation { continuation in
            callbackQueue.async {
                continuation.resume()
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
#endif
