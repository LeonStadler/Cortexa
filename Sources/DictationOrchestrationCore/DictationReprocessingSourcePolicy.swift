public enum DictationReprocessingSource: Equatable, Sendable {
    case savedASRCheckpoint(transcript: String)
    case confirmedAudio
    case activeResult(transcript: String)
}

public enum DictationReprocessingSourceSelectionError: Error, Equatable, Sendable {
    case confirmedAudioHasNoCompatibleASRConfiguration
    case noRecoverableSource
}

/// Selects the earliest valid reprocessing input while preserving completed checkpoints.
public struct DictationReprocessingSourcePolicy {
    public init() {}

    public func select(
        savedASRTranscript: String?,
        hasConfirmedAudio: Bool,
        hasCompatibleASRConfiguration: Bool,
        activeResultTranscript: String?,
        pipelineVersion: Int
    ) throws -> DictationReprocessingSource {
        if let savedASRTranscript, !savedASRTranscript.isEmpty {
            return .savedASRCheckpoint(transcript: savedASRTranscript)
        }
        if hasConfirmedAudio, hasCompatibleASRConfiguration {
            return .confirmedAudio
        }
        if pipelineVersion > 0, let activeResultTranscript {
            return .activeResult(transcript: activeResultTranscript)
        }
        if hasConfirmedAudio {
            throw DictationReprocessingSourceSelectionError.confirmedAudioHasNoCompatibleASRConfiguration
        }
        throw DictationReprocessingSourceSelectionError.noRecoverableSource
    }
}
