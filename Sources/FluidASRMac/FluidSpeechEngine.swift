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
    public var onPartial: ((PartialTranscript) -> Void)?
    public var onFinalSegment: ((FinalSegment) -> Void)?
    public var onFailure: ((Error) -> Void)?
    public var onDiagnostic: ((String) -> Void)?
    private let lock = NSLock()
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

    public init() {}

    public func prepare(modelAt path: URL, config: ASRCore.ASRConfig) async throws {
        let preparationGeneration = locked { () -> UInt64 in
            generation &+= 1
            running = false
            audio = FluidStreamingAudioBuffer(retention: .fullRecording)
            committed = []
            manager = nil
            language = nil
            self.config = nil
            partialTask?.cancel()
            return generation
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
            guard locked({ generation == preparationGeneration }) else { throw CancellationError() }
            throw error
        }
        let selectedLanguage = config.languageHint.flatMap(Language.init(rawValue:))
        guard locked({ generation == preparationGeneration }) else { throw CancellationError() }
        var state = try TdtDecoderState()
        do {
            _ = try await loaded.transcribe(
                [Float](repeating: 0, count: 16_000), decoderState: &state, language: selectedLanguage)
        } catch {
            guard locked({ generation == preparationGeneration }) else { throw CancellationError() }
            throw error
        }
        try Task.checkCancellation()
        let installed = locked { () -> Bool in
            guard generation == preparationGeneration else { return false }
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
        let snapshot = locked { () -> (AsrManager, [Float], UInt64, Int, Language?)? in
            guard running, !decoding, let manager else { return nil }
            decoding = true
            let window = audio.nextWindow()
            return (manager, window.samples, generation, window.offset, language)
        }
        guard let snapshot else { return }
        let task = Task.detached { [self] in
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
                if let partial { onPartial?(partial) }
            } catch {
                failed = true
                if locked({ running && generation == snapshot.2 }) { onFailure?(error) }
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
        let accepted = locked { () -> Bool in
            guard generation == snapshot.2 else { return false }
            partialTask = task
            return true
        }
        if !accepted { task.cancel() }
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
    }

    public func cancelStreaming() {
        resetStreaming()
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
                  storedConfig.modelID == configuration.modelID,
                  storedConfig.backend == configuration.backend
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

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
#endif
