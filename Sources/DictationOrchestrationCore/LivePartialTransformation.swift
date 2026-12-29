import AIProcessingCore
import ASRCore
import Foundation
import SessionCore

public struct LiveInsertionRequest: Equatable, Sendable {
    public let generation: UInt64
    public let sequence: UInt64
    public let text: String

    public init(generation: UInt64, sequence: UInt64, text: String) {
        self.generation = generation
        self.sequence = sequence
        self.text = text
    }
}

public struct LiveInsertionVersion: Equatable, Sendable {
    public let generation: UInt64
    public let sequence: UInt64

    public init(generation: UInt64, sequence: UInt64) {
        self.generation = generation
        self.sequence = sequence
    }
}

/// Normalizes partial ASR output and turns an admitted stable commit into insertion text.
/// Session admission and mutation remain with the caller.
public final class LivePartialTransformer {
    private let textProcessor = DictationTextProcessor()
    private let stabilizer: StreamingCommitStabilizer

    public init(stabilizer: StreamingCommitStabilizer = StreamingCommitStabilizer(stabilityThreshold: 2)) {
        self.stabilizer = stabilizer
    }

    public func resetStabilizer() {
        stabilizer.reset()
    }

    public func prepare(_ partial: PartialTranscript) -> PartialTranscript? {
        let text = textProcessor.sanitize(
            textProcessor.normalize(partial.text), stage: .live)
        guard !text.isEmpty else { return nil }
        return PartialTranscript(
            text: text,
            sequenceNumber: partial.sequenceNumber,
            timestamp: partial.timestamp)
    }

    public func stabilize(_ partial: PartialTranscript) -> StableCommitResult {
        stabilizer.ingestPartial(partial.text)
    }

    public func makeRequest(
        from partial: PartialTranscript,
        stableCommit: StableCommitResult,
        generation: UInt64,
        locale: Locale,
        applySnippets: (String, Locale) -> String
    ) -> LiveInsertionRequest {
        let committedWithSnippets = applySnippets(stableCommit.committedPrefix, locale)
        let mergedPatchText = textProcessor.sanitize(
            textProcessor.normalize(committedWithSnippets + stableCommit.tail),
            stage: .live)
        return LiveInsertionRequest(
            generation: generation,
            sequence: UInt64(max(partial.sequenceNumber, 0)),
            text: mergedPatchText)
    }
}
