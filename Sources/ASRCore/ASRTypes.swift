import Foundation

public enum LatencyProfile: String, Sendable, Codable {
    case streaming
    case quality
}

public enum ASRTranslationMode: String, Sendable, Codable, Equatable {
    case original
    case toEnglish
}

/// Decoder controls understood only by the Whisper runtime adapter.
public struct WhisperDecodingOptions: Sendable, Codable, Equatable {
    public let threadCount: Int
    public let beamSize: Int
    public let chunkMilliseconds: Int

    public init(threadCount: Int, beamSize: Int, chunkMilliseconds: Int) {
        self.threadCount = threadCount
        self.beamSize = beamSize
        self.chunkMilliseconds = chunkMilliseconds
    }

    public static func defaults(for latencyProfile: LatencyProfile) -> WhisperDecodingOptions {
        WhisperDecodingOptions(
            threadCount: 0,
            beamSize: latencyProfile == .streaming ? 1 : 5,
            chunkMilliseconds: latencyProfile == .streaming ? 280 : 600)
    }

    public func finalizationOptions(for latencyProfile: LatencyProfile) -> WhisperDecodingOptions {
        WhisperDecodingOptions(
            threadCount: threadCount,
            beamSize: max(beamSize, latencyProfile == .streaming ? 3 : 5),
            chunkMilliseconds: max(
                chunkMilliseconds,
                latencyProfile == .streaming ? 420 : 560))
    }
}

public struct ASRConfig: Sendable, Codable, Equatable {
    public let languageHint: String?
    public let initialPrompt: String?
    public let translationMode: ASRTranslationMode
    public let modelID: String
    public let maximumRecordingDurationSeconds: Int?
    public let latencyProfile: LatencyProfile
    public let whisperDecodingOptions: WhisperDecodingOptions?

    public init(
        languageHint: String?,
        initialPrompt: String? = nil,
        translationMode: ASRTranslationMode = .original,
        modelID: String,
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
        self.maximumRecordingDurationSeconds = maximumRecordingDurationSeconds
        self.latencyProfile = latencyProfile
        if threadCount != nil || beamSize != nil || chunkMilliseconds != nil {
            let defaults = WhisperDecodingOptions.defaults(for: latencyProfile)
            whisperDecodingOptions = WhisperDecodingOptions(
                threadCount: threadCount ?? defaults.threadCount,
                beamSize: beamSize ?? defaults.beamSize,
                chunkMilliseconds: chunkMilliseconds ?? defaults.chunkMilliseconds)
        } else {
            whisperDecodingOptions = nil
        }
    }

    public init(
        languageHint: String?,
        initialPrompt: String? = nil,
        translationMode: ASRTranslationMode = .original,
        modelID: String,
        maximumRecordingDurationSeconds: Int? = nil,
        latencyProfile: LatencyProfile,
        whisperDecodingOptions: WhisperDecodingOptions?
    ) {
        self.languageHint = languageHint
        self.initialPrompt = initialPrompt
        self.translationMode = translationMode
        self.modelID = modelID
        self.maximumRecordingDurationSeconds = maximumRecordingDurationSeconds
        self.latencyProfile = latencyProfile
        self.whisperDecodingOptions = whisperDecodingOptions
    }

    @available(*, deprecated, message: "Use whisperDecodingOptions?.threadCount")
    public var threadCount: Int {
        whisperDecodingOptions?.threadCount
            ?? WhisperDecodingOptions.defaults(for: latencyProfile).threadCount
    }

    @available(*, deprecated, message: "Use whisperDecodingOptions?.beamSize")
    public var beamSize: Int {
        whisperDecodingOptions?.beamSize
            ?? WhisperDecodingOptions.defaults(for: latencyProfile).beamSize
    }

    @available(*, deprecated, message: "Use whisperDecodingOptions?.chunkMilliseconds")
    public var chunkMilliseconds: Int {
        whisperDecodingOptions?.chunkMilliseconds
            ?? WhisperDecodingOptions.defaults(for: latencyProfile).chunkMilliseconds
    }

    @available(*, deprecated, message: "Use the Whisper engine's finalTranscriptionConfiguration(for:) method")
    public func finalizationConfiguration() -> ASRConfig {
        let currentOptions = whisperDecodingOptions
            ?? WhisperDecodingOptions.defaults(for: latencyProfile)
        return ASRConfig(
            languageHint: languageHint,
            initialPrompt: initialPrompt,
            translationMode: translationMode,
            modelID: modelID,
            maximumRecordingDurationSeconds: maximumRecordingDurationSeconds,
            latencyProfile: .quality,
            whisperDecodingOptions: currentOptions.finalizationOptions(for: latencyProfile))
    }

    private enum CodingKeys: String, CodingKey {
        case languageHint
        case initialPrompt
        case translationMode
        case modelID
        case maximumRecordingDurationSeconds
        case latencyProfile
        case whisperDecodingOptions
        case threadCount
        case beamSize
        case chunkMilliseconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        languageHint = try container.decodeIfPresent(String.self, forKey: .languageHint)
        initialPrompt = try container.decodeIfPresent(String.self, forKey: .initialPrompt)
        translationMode = try container.decodeIfPresent(ASRTranslationMode.self, forKey: .translationMode) ?? .original
        modelID = try container.decode(String.self, forKey: .modelID)
        maximumRecordingDurationSeconds = try container.decodeIfPresent(Int.self, forKey: .maximumRecordingDurationSeconds)
        latencyProfile = try container.decode(LatencyProfile.self, forKey: .latencyProfile)
        if let nestedOptions = try container.decodeIfPresent(
            WhisperDecodingOptions.self,
            forKey: .whisperDecodingOptions) {
            whisperDecodingOptions = nestedOptions
        } else {
            let legacyKeys = [CodingKeys.threadCount, .beamSize, .chunkMilliseconds]
            let presentLegacyKeys = legacyKeys.filter { container.contains($0) }
            guard presentLegacyKeys.isEmpty || presentLegacyKeys.count == legacyKeys.count else {
                throw DecodingError.dataCorrupted(DecodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "Legacy Whisper decoder fields must be either all present or all absent."))
            }
            if presentLegacyKeys.count == legacyKeys.count {
                whisperDecodingOptions = WhisperDecodingOptions(
                    threadCount: try container.decode(Int.self, forKey: .threadCount),
                    beamSize: try container.decode(Int.self, forKey: .beamSize),
                    chunkMilliseconds: try container.decode(Int.self, forKey: .chunkMilliseconds))
            } else {
                whisperDecodingOptions = nil
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(languageHint, forKey: .languageHint)
        try container.encodeIfPresent(initialPrompt, forKey: .initialPrompt)
        try container.encode(translationMode, forKey: .translationMode)
        try container.encode(modelID, forKey: .modelID)
        try container.encodeIfPresent(maximumRecordingDurationSeconds, forKey: .maximumRecordingDurationSeconds)
        try container.encode(latencyProfile, forKey: .latencyProfile)
        try container.encodeIfPresent(whisperDecodingOptions, forKey: .whisperDecodingOptions)
    }

    public func replacingWhisperDecodingOptions(
        _ options: WhisperDecodingOptions?
    ) -> ASRConfig {
        ASRConfig(
            languageHint: languageHint,
            initialPrompt: initialPrompt,
            translationMode: translationMode,
            modelID: modelID,
            maximumRecordingDurationSeconds: maximumRecordingDurationSeconds,
            latencyProfile: latencyProfile,
            whisperDecodingOptions: options)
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
