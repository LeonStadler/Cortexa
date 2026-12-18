import Foundation

public enum DictationJobState: String, Codable, Sendable {
    case capturing
    case processing
    case interrupted
    case failed
    case readyForReview
    case completed
    case deleting
}

public enum DictationPipeline: String, Codable, Sendable {
    case live
    case finalize
    case reprocess
}

public enum ProcessingAttemptState: String, Codable, Sendable {
    case queued
    case running
    case interrupted
    case failed
    case succeeded
    case cancelled
}

public enum DictationDeliveryStatus: String, Codable, Sendable {
    case unknown
    case pending
    case notRequested
    case inserted
    case copiedToClipboard
    case failed
}

public enum DictationProcessingCheckpointStage: String, Codable, Sendable {
    case capture = "capture"
    case audio = "audio"
    case audioReady = "audio-ready"
    case asr = "asr"
    case text = "text"
    case asrComplete = "asr-complete"
    case complete = "complete"
    case legacyHistoryImport = "legacy-history-import"
}

public struct SnapshotSnippetRule: Codable, Equatable, Sendable {
    public let id: UUID
    public let trigger: String
    public let replacement: String
    public let caseSensitive: Bool
    public let localeIdentifier: String?

    public init(id: UUID, trigger: String, replacement: String, caseSensitive: Bool, localeIdentifier: String?) {
        self.id = id
        self.trigger = trigger
        self.replacement = replacement
        self.caseSensitive = caseSensitive
        self.localeIdentifier = localeIdentifier
    }
}

public struct SnapshotDictionaryTerm: Codable, Equatable, Sendable {
    public let id: UUID
    public let term: String
    public let category: String
    public let languageCode: String?

    public init(id: UUID, term: String, category: String, languageCode: String?) {
        self.id = id
        self.term = term
        self.category = category
        self.languageCode = languageCode
    }
}

public struct SnapshotAudioProcessingOptions: Codable, Equatable, Sendable {
    public let inputLevelCompensationEnabled: Bool
    public let silenceRemovalEnabled: Bool
    public let dynamicNormalizationEnabled: Bool
    public let noiseSuppressionLevel: Float

    public init(
        inputLevelCompensationEnabled: Bool,
        silenceRemovalEnabled: Bool,
        dynamicNormalizationEnabled: Bool,
        noiseSuppressionLevel: Float
    ) {
        self.inputLevelCompensationEnabled = inputLevelCompensationEnabled
        self.silenceRemovalEnabled = silenceRemovalEnabled
        self.dynamicNormalizationEnabled = dynamicNormalizationEnabled
        self.noiseSuppressionLevel = noiseSuppressionLevel
    }
}

public struct SnapshotASROptions: Codable, Equatable, Sendable {
    public let effectiveLatencyProfile: String
    public let effectiveThreadCount: Int
    public let effectiveBeamSize: Int
    public let effectiveChunkMilliseconds: Int
    public let maximumRecordingDurationSeconds: Int?
    public let whisperDecodingOptions: SnapshotWhisperDecodingOptions?

    public init(
        effectiveLatencyProfile: String,
        effectiveThreadCount: Int,
        effectiveBeamSize: Int,
        effectiveChunkMilliseconds: Int,
        maximumRecordingDurationSeconds: Int?
    ) {
        self.init(
            effectiveLatencyProfile: effectiveLatencyProfile,
            effectiveThreadCount: effectiveThreadCount,
            effectiveBeamSize: effectiveBeamSize,
            effectiveChunkMilliseconds: effectiveChunkMilliseconds,
            maximumRecordingDurationSeconds: maximumRecordingDurationSeconds,
            whisperDecodingOptions: nil)
    }

    public init(
        effectiveLatencyProfile: String,
        effectiveThreadCount: Int,
        effectiveBeamSize: Int,
        effectiveChunkMilliseconds: Int,
        maximumRecordingDurationSeconds: Int?,
        whisperDecodingOptions: SnapshotWhisperDecodingOptions?
    ) {
        self.effectiveLatencyProfile = effectiveLatencyProfile
        self.effectiveThreadCount = effectiveThreadCount
        self.effectiveBeamSize = effectiveBeamSize
        self.effectiveChunkMilliseconds = effectiveChunkMilliseconds
        self.maximumRecordingDurationSeconds = maximumRecordingDurationSeconds
        self.whisperDecodingOptions = whisperDecodingOptions
    }
}

/// Runtime-specific decoder controls persisted for Whisper attempts only.
public struct SnapshotWhisperDecodingOptions: Codable, Equatable, Sendable {
    public let threadCount: Int
    public let beamSize: Int
    public let chunkMilliseconds: Int

    public init(threadCount: Int, beamSize: Int, chunkMilliseconds: Int) {
        self.threadCount = threadCount
        self.beamSize = beamSize
        self.chunkMilliseconds = chunkMilliseconds
    }
}

/// Explicit, secret-free options used to shape AI processing and prompts.
public struct SnapshotAIOptions: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let applyDuringLiveInsertion: Bool
    public let applyToFinalResult: Bool
    public let revisionGoal: String
    public let formattingMode: String
    public let writingStyle: String
    public let salutation: String
    public let cleanupEnabled: Bool
    public let cleanupIntensity: Double
    public let toneAdjustmentEnabled: Bool
    public let salutationAdjustmentEnabled: Bool
    public let formatAdaptationEnabled: Bool

    public init(
        enabled: Bool,
        applyDuringLiveInsertion: Bool,
        applyToFinalResult: Bool,
        revisionGoal: String,
        formattingMode: String,
        writingStyle: String,
        salutation: String,
        cleanupEnabled: Bool,
        cleanupIntensity: Double,
        toneAdjustmentEnabled: Bool,
        salutationAdjustmentEnabled: Bool,
        formatAdaptationEnabled: Bool
    ) {
        self.enabled = enabled
        self.applyDuringLiveInsertion = applyDuringLiveInsertion
        self.applyToFinalResult = applyToFinalResult
        self.revisionGoal = revisionGoal
        self.formattingMode = formattingMode
        self.writingStyle = writingStyle
        self.salutation = salutation
        self.cleanupEnabled = cleanupEnabled
        self.cleanupIntensity = cleanupIntensity
        self.toneAdjustmentEnabled = toneAdjustmentEnabled
        self.salutationAdjustmentEnabled = salutationAdjustmentEnabled
        self.formatAdaptationEnabled = formatAdaptationEnabled
    }
}

/// Versioned settings required to reproduce an attempt. Focused-field context is transient user content and is not persisted.
public struct DictationConfigurationSnapshot: Codable, Equatable, Sendable {
    public let snapshotSchemaVersion: Int
    public let pipelineVersion: Int
    public let modelProviderID: String
    public let modelID: String
    public let modelRevision: String?
    public let languageCode: String
    public let translationEnabled: Bool
    public let preprocessingVersion: Int
    public let audioProcessing: SnapshotAudioProcessingOptions
    public let asrOptions: SnapshotASROptions
    public let aiProviderID: String?
    public let aiModelID: String?
    public let snippetRules: [SnapshotSnippetRule]
    public let dictionaryTerms: [String]
    public let aiOptions: SnapshotAIOptions
    public let asrPrompt: String?
    /// Full historical dictionary records are retained when a pre-v3 snapshot is read.
    public let legacyDictionaryTerms: [SnapshotDictionaryTerm]?

    private let wasMissingAudioProcessingOptions: Bool
    private let wasMissingASROptions: Bool

    public var hasCompleteReprocessingOptions: Bool {
        !wasMissingAudioProcessingOptions && !wasMissingASROptions
    }

    public init(
        snapshotSchemaVersion: Int,
        pipelineVersion: Int,
        modelProviderID: String,
        modelID: String,
        modelRevision: String?,
        languageCode: String,
        translationEnabled: Bool,
        preprocessingVersion: Int,
        audioProcessing: SnapshotAudioProcessingOptions,
        asrOptions: SnapshotASROptions,
        aiProviderID: String?,
        aiModelID: String?,
        snippetRules: [SnapshotSnippetRule],
        dictionaryTerms: [String],
        aiOptions: SnapshotAIOptions,
        asrPrompt: String?
    ) {
        self.snapshotSchemaVersion = snapshotSchemaVersion
        self.pipelineVersion = pipelineVersion
        self.modelProviderID = modelProviderID
        self.modelID = modelID
        self.modelRevision = modelRevision
        self.languageCode = languageCode
        self.translationEnabled = translationEnabled
        self.preprocessingVersion = preprocessingVersion
        self.audioProcessing = audioProcessing
        self.asrOptions = asrOptions
        self.aiProviderID = aiProviderID
        self.aiModelID = aiModelID
        self.snippetRules = snippetRules
        self.dictionaryTerms = dictionaryTerms
        self.aiOptions = aiOptions
        self.asrPrompt = asrPrompt
        self.legacyDictionaryTerms = nil
        wasMissingAudioProcessingOptions = false
        wasMissingASROptions = false
    }

    private enum CodingKeys: String, CodingKey {
        case snapshotSchemaVersion
        case pipelineVersion
        case modelProviderID
        case modelID
        case modelRevision
        case languageCode
        case translationEnabled
        case preprocessingVersion
        case audioProcessing
        case asrOptions
        case aiProviderID
        case aiModelID
        case snippetRules
        case dictionaryTerms
        case aiOptions
        case asrPrompt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        snapshotSchemaVersion = try container.decode(Int.self, forKey: .snapshotSchemaVersion)
        pipelineVersion = try container.decode(Int.self, forKey: .pipelineVersion)
        modelProviderID = try container.decode(String.self, forKey: .modelProviderID)
        modelID = try container.decode(String.self, forKey: .modelID)
        modelRevision = try container.decodeIfPresent(String.self, forKey: .modelRevision)
        languageCode = try container.decode(String.self, forKey: .languageCode)
        translationEnabled = try container.decode(Bool.self, forKey: .translationEnabled)
        preprocessingVersion = try container.decode(Int.self, forKey: .preprocessingVersion)

        let decodedAudioProcessing = try container.decodeIfPresent(
            SnapshotAudioProcessingOptions.self,
            forKey: .audioProcessing)
        wasMissingAudioProcessingOptions = decodedAudioProcessing == nil
        audioProcessing = decodedAudioProcessing ?? Self.legacyAudioProcessingOptions

        let decodedASROptions = try container.decodeIfPresent(
            SnapshotASROptions.self,
            forKey: .asrOptions)
        wasMissingASROptions = decodedASROptions == nil
        asrOptions = decodedASROptions ?? Self.legacyASROptions

        aiProviderID = try container.decodeIfPresent(String.self, forKey: .aiProviderID)
        aiModelID = try container.decodeIfPresent(String.self, forKey: .aiModelID)
        snippetRules = try container.decode([SnapshotSnippetRule].self, forKey: .snippetRules)
        aiOptions = try container.decode(SnapshotAIOptions.self, forKey: .aiOptions)
        asrPrompt = try container.decodeIfPresent(String.self, forKey: .asrPrompt)

        if let terms = try? container.decode([String].self, forKey: .dictionaryTerms) {
            dictionaryTerms = terms
            legacyDictionaryTerms = nil
        } else {
            let historicalTerms = try container.decode(
                [SnapshotDictionaryTerm].self,
                forKey: .dictionaryTerms)
            dictionaryTerms = historicalTerms.map(\.term)
            legacyDictionaryTerms = historicalTerms
        }

    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(snapshotSchemaVersion, forKey: .snapshotSchemaVersion)
        try container.encode(pipelineVersion, forKey: .pipelineVersion)
        try container.encode(modelProviderID, forKey: .modelProviderID)
        try container.encode(modelID, forKey: .modelID)
        try container.encodeIfPresent(modelRevision, forKey: .modelRevision)
        try container.encode(languageCode, forKey: .languageCode)
        try container.encode(translationEnabled, forKey: .translationEnabled)
        try container.encode(preprocessingVersion, forKey: .preprocessingVersion)
        if !wasMissingAudioProcessingOptions {
            try container.encode(audioProcessing, forKey: .audioProcessing)
        }
        if !wasMissingASROptions {
            try container.encode(asrOptions, forKey: .asrOptions)
        }
        try container.encodeIfPresent(aiProviderID, forKey: .aiProviderID)
        try container.encodeIfPresent(aiModelID, forKey: .aiModelID)
        try container.encode(snippetRules, forKey: .snippetRules)
        if let legacyDictionaryTerms {
            try container.encode(legacyDictionaryTerms, forKey: .dictionaryTerms)
        } else {
            try container.encode(dictionaryTerms, forKey: .dictionaryTerms)
        }
        try container.encode(aiOptions, forKey: .aiOptions)
        try container.encodeIfPresent(asrPrompt, forKey: .asrPrompt)
    }

    private static let legacyAudioProcessingOptions = SnapshotAudioProcessingOptions(
        inputLevelCompensationEnabled: false,
        silenceRemovalEnabled: false,
        dynamicNormalizationEnabled: false,
        noiseSuppressionLevel: 0)

    private static let legacyASROptions = SnapshotASROptions(
        effectiveLatencyProfile: "legacy",
        effectiveThreadCount: 0,
        effectiveBeamSize: 0,
        effectiveChunkMilliseconds: 0,
        maximumRecordingDurationSeconds: nil)
}

extension DictationConfigurationSnapshot {
    /// Marks history that predates stored settings and audio. These records are displayable
    /// but intentionally do not claim to be reproducible processing attempts.
    static func legacyHistoryImport(languageCode: String) -> DictationConfigurationSnapshot {
        DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1,
            pipelineVersion: 0,
            modelProviderID: "legacy-history",
            modelID: "unavailable",
            modelRevision: nil,
            languageCode: languageCode,
            translationEnabled: false,
            preprocessingVersion: 0,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0
            ),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: "legacy",
                effectiveThreadCount: 0,
                effectiveBeamSize: 0,
                effectiveChunkMilliseconds: 0,
                maximumRecordingDurationSeconds: nil
            ),
            aiProviderID: nil,
            aiModelID: nil,
            snippetRules: [],
            dictionaryTerms: [],
            aiOptions: SnapshotAIOptions(
                enabled: false,
                applyDuringLiveInsertion: false,
                applyToFinalResult: false,
                revisionGoal: "",
                formattingMode: "",
                writingStyle: "",
                salutation: "",
                cleanupEnabled: false,
                cleanupIntensity: 0,
                toneAdjustmentEnabled: false,
                salutationAdjustmentEnabled: false,
                formatAdaptationEnabled: false
            ),
            asrPrompt: nil
        )
    }
}

public struct DictationJob: Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public var updatedAt: Date
    public var state: DictationJobState
    public var activeResultRevisionID: UUID?

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        state: DictationJobState,
        activeResultRevisionID: UUID?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.state = state
        self.activeResultRevisionID = activeResultRevisionID
    }
}

public struct DictationProcessingAttempt: Equatable, Sendable {
    public let id: UUID
    public let jobID: UUID
    public let pipeline: DictationPipeline
    public var state: ProcessingAttemptState
    public let configuration: DictationConfigurationSnapshot
    public let createdAt: Date
    public var updatedAt: Date
    public var checkpointStage: String?
    public var checkpointOffset: Int64
    public var failureMessage: String?
    public var asrTranscript: String?
    public var recognizedLanguageCode: String?
    /// Stable input revision for text processing. Kept even if the revision is removed.
    public var sourceResultRevisionID: UUID?

    public init(
        id: UUID,
        jobID: UUID,
        pipeline: DictationPipeline,
        state: ProcessingAttemptState,
        configuration: DictationConfigurationSnapshot,
        createdAt: Date,
        updatedAt: Date,
        checkpointStage: String?,
        checkpointOffset: Int64,
        failureMessage: String?
    ) {
        self.id = id
        self.jobID = jobID
        self.pipeline = pipeline
        self.state = state
        self.configuration = configuration
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.checkpointStage = checkpointStage
        self.checkpointOffset = checkpointOffset
        self.failureMessage = failureMessage
        self.asrTranscript = nil
        self.recognizedLanguageCode = nil
        self.sourceResultRevisionID = nil
    }
}

public struct DictationResultRevision: Equatable, Sendable {
    public let id: UUID
    public let jobID: UUID
    public let attemptID: UUID
    public let version: Int
    public let transcript: String
    public let createdAt: Date
    public let isActive: Bool
    public let deliveryStatus: DictationDeliveryStatus
    public let deliveryFailureDetail: String?

    public init(
        id: UUID,
        jobID: UUID,
        attemptID: UUID,
        version: Int,
        transcript: String,
        createdAt: Date,
        isActive: Bool
    ) {
        self.init(
            id: id,
            jobID: jobID,
            attemptID: attemptID,
            version: version,
            transcript: transcript,
            createdAt: createdAt,
            isActive: isActive,
            deliveryStatus: .notRequested,
            deliveryFailureDetail: nil
        )
    }

    public init(
        id: UUID,
        jobID: UUID,
        attemptID: UUID,
        version: Int,
        transcript: String,
        createdAt: Date,
        isActive: Bool,
        deliveryStatus: DictationDeliveryStatus,
        deliveryFailureDetail: String?
    ) {
        self.id = id
        self.jobID = jobID
        self.attemptID = attemptID
        self.version = version
        self.transcript = transcript
        self.createdAt = createdAt
        self.isActive = isActive
        self.deliveryStatus = deliveryStatus
        self.deliveryFailureDetail = deliveryFailureDetail
    }
}

public struct StoredHistoryResult: Equatable, Sendable {
    public let jobID: UUID
    public let createdAt: Date
    public let transcript: String
    public let languageCode: String
    public let pipeline: DictationPipeline?
    public let deliveryStatus: DictationDeliveryStatus
    public let deliveryFailureDetail: String?
}

/// A completed entry read from the pre-SQLite macOS history file.
public struct LegacyTranscriptRecord: Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let transcript: String
    public let languageCode: String
    public let mode: String

    public init(id: UUID, createdAt: Date, transcript: String, languageCode: String, mode: String) {
        self.id = id
        self.createdAt = createdAt
        self.transcript = transcript
        self.languageCode = languageCode
        self.mode = mode
    }
}

public enum JobPersistenceError: Error, Equatable, Sendable {
    case database(code: Int32, message: String, operation: String)
    case notFound(entity: String, id: UUID)
    case jobIsDeleting(id: UUID)
    case idempotencyConflict(entity: String, id: UUID)
    case transactionRollbackFailed(originalError: String, rollbackError: String)
    case invalidData(String)
}

extension JobPersistenceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .database(code, message, operation):
            return "Datenbankfehler bei \(operation) (\(code)): \(message)"
        case let .notFound(entity, id):
            return "\(entity) \(id.uuidString) wurde nicht gefunden."
        case let .jobIsDeleting(id):
            return "Diktat \(id.uuidString) wird bereits gelöscht."
        case let .idempotencyConflict(entity, id):
            return "Widersprüchliche Daten für \(entity) \(id.uuidString)."
        case let .transactionRollbackFailed(originalError, rollbackError):
            return "Datenbankvorgang fehlgeschlagen: \(originalError). Rollback fehlgeschlagen: \(rollbackError)"
        case let .invalidData(message):
            return message
        }
    }
}
