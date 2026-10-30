import Foundation

public enum ASRBackend: String, Sendable, Codable {
    case whisperCpp
    case fluidAudio
    case coreMLHybrid
    case nemoSpeech
}

public enum LatencyProfile: String, Sendable, Codable {
    case streaming
    case quality
}

public enum ASRTranslationMode: String, Sendable, Codable, Equatable {
    case original
    case toEnglish
}

public struct ASRConfig: Sendable, Codable, Equatable {
    public let languageHint: String?
    public let initialPrompt: String?
    public let translationMode: ASRTranslationMode
    public let modelID: String
    public let backend: ASRBackend
    public let maximumRecordingDurationSeconds: Int?
    public let latencyProfile: LatencyProfile
    public let threadCount: Int
    public let beamSize: Int
    public let chunkMilliseconds: Int

    public init(
        languageHint: String?,
        initialPrompt: String? = nil,
        translationMode: ASRTranslationMode = .original,
        modelID: String,
        backend: ASRBackend,
        maximumRecordingDurationSeconds: Int? = nil,
        latencyProfile: LatencyProfile,
        threadCount: Int? = nil,
        beamSize: Int? = nil,
        chunkMilliseconds: Int? = nil
    ) {
        self.languageHint = languageHint
        self.initialPrompt = initialPrompt
        self.translationMode = translationMode
        self.modelID = modelID
        self.backend = backend
        self.maximumRecordingDurationSeconds = maximumRecordingDurationSeconds
        self.latencyProfile = latencyProfile
        self.threadCount = threadCount ?? 0
        self.beamSize = beamSize ?? (latencyProfile == .streaming ? 1 : 5)
        self.chunkMilliseconds = chunkMilliseconds ?? (latencyProfile == .streaming ? 280 : 600)
    }

    public func finalizationConfiguration() -> ASRConfig {
        let boostedBeam = max(beamSize, latencyProfile == .streaming ? 3 : 5)
        let boostedChunk = max(
            chunkMilliseconds,
            latencyProfile == .streaming ? 420 : 560)
        return ASRConfig(
            languageHint: languageHint,
            initialPrompt: initialPrompt,
            translationMode: translationMode,
            modelID: modelID,
            backend: backend,
            maximumRecordingDurationSeconds: maximumRecordingDurationSeconds,
            latencyProfile: .quality,
            threadCount: threadCount,
            beamSize: boostedBeam,
            chunkMilliseconds: boostedChunk)
    }
}

public struct PartialTranscript: Sendable, Equatable {
    public let text: String
    public let sequenceNumber: Int
    public let timestamp: Date

    public init(text: String, sequenceNumber: Int, timestamp: Date = Date()) {
        self.text = text
        self.sequenceNumber = sequenceNumber
        self.timestamp = timestamp
    }
}

public struct FinalSegment: Sendable, Equatable {
    public let text: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval

    public init(text: String, startTime: TimeInterval, endTime: TimeInterval) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
    }
}

public struct FinalTranscript: Sendable, Equatable {
    public let text: String
    public let segments: [FinalSegment]
    public let language: String?

    public init(text: String, segments: [FinalSegment], language: String?) {
        self.text = text
        self.segments = segments
        self.language = language
    }
}

public struct AudioChunk: Sendable {
    public let pcm16kMonoFloat: [Float]
    public let sampleRate: Int
    public let channelCount: Int
    public let frameCount: Int
    public let timestamp: Date

    public init(
        pcm16kMonoFloat: [Float],
        sampleRate: Int,
        channelCount: Int,
        frameCount: Int,
        timestamp: Date = Date()
    ) {
        self.pcm16kMonoFloat = pcm16kMonoFloat
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.frameCount = frameCount
        self.timestamp = timestamp
    }
}

public enum AudioInterruptionEvent: Sendable, Equatable {
    case began(reason: String)
    case ended(shouldResume: Bool)
    case routeChanged(description: String)
}

public enum ASREngineError: Error, LocalizedError {
    case modelNotLoaded
    case unsupportedModel(String)
    case engineAlreadyRunning
    case engineBusy
    case engineNotRunning
    case fileTranscriptionRequired
    case invalidAudioBuffer
    case streamingBacklogExceeded(seconds: Int)
    case recordingDurationExceeded(seconds: Int)
    case backendUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "No model has been loaded."
        case let .unsupportedModel(modelID):
            return "The selected ASR adapter does not support model \(modelID)."
        case .engineAlreadyRunning:
            return "Streaming already started."
        case .engineBusy:
            return "A previous inference operation is still winding down. Try again shortly."
        case .engineNotRunning:
            return "Streaming has not been started."
        case .fileTranscriptionRequired:
            return "This streaming session requires final transcription from its audio file."
        case .invalidAudioBuffer:
            return "Audio input buffer is invalid."
        case let .streamingBacklogExceeded(seconds):
            return "Live audio processing exceeded its \(seconds)-second backlog limit. The recording can be recovered from its saved audio."
        case let .recordingDurationExceeded(seconds):
            return "Recording exceeded the model's maximum supported duration of \(seconds) seconds. Stop and start a new dictation."
        case let .backendUnavailable(reason):
            return "ASR backend unavailable: \(reason)"
        }
    }
}
