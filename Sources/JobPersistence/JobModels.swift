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

    public init(
        effectiveLatencyProfile: String,
        effectiveThreadCount: Int,
        effectiveBeamSize: Int,
        effectiveChunkMilliseconds: Int,
        maximumRecordingDurationSeconds: Int?
    ) {
        self.effectiveLatencyProfile = effectiveLatencyProfile
        self.effectiveThreadCount = effectiveThreadCount
        self.effectiveBeamSize = effectiveBeamSize
        self.effectiveChunkMilliseconds = effectiveChunkMilliseconds
        self.maximumRecordingDurationSeconds = maximumRecordingDurationSeconds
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

/// Versioned, non-secret settings required to reproduce an attempt. Prompt context is user content and is stored locally.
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
    public let dictionaryTerms: [SnapshotDictionaryTerm]
    public let aiOptions: SnapshotAIOptions
    public let asrPrompt: String?
    public let aiPromptContext: String?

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
        dictionaryTerms: [SnapshotDictionaryTerm],
        aiOptions: SnapshotAIOptions,
        asrPrompt: String?,
        aiPromptContext: String?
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
        self.aiPromptContext = aiPromptContext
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

    public init(
        id: UUID,
        jobID: UUID,
        attemptID: UUID,
        version: Int,
        transcript: String,
        createdAt: Date,
        isActive: Bool
    ) {
        self.id = id
        self.jobID = jobID
        self.attemptID = attemptID
        self.version = version
        self.transcript = transcript
        self.createdAt = createdAt
        self.isActive = isActive
    }
}

public enum JobPersistenceError: Error, Equatable, Sendable {
    case database(code: Int32, message: String, operation: String)
    case notFound(entity: String, id: UUID)
    case idempotencyConflict(entity: String, id: UUID)
    case transactionRollbackFailed(originalError: String, rollbackError: String)
    case invalidData(String)
}
