import AIProcessingCore
import ASRCore
import DictationOrchestrationCore
import Foundation
import SessionCore

enum LiveTranscriptAdmissionPolicy {
    static func shouldAcceptPartial(hasLockedTarget: Bool, speechActivityDetected: Bool) -> Bool {
        hasLockedTarget || speechActivityDetected
    }
}

/// Builds the versioned text request produced by an admitted ASR partial.
/// Callers serialize all methods alongside their authoritative session state.
final class LiveTranscriptUpdateCoordinator {
    private let textProcessor = DictationTextProcessor()
    private var generation: UInt64 = 0
    private var stabilizer = StreamingCommitStabilizer(stabilityThreshold: 2)
    private var latestVersion: LiveInsertionVersion?

    var currentVersion: LiveInsertionVersion? {
        latestVersion
    }

    func configure(generation: UInt64, stabilizer: StreamingCommitStabilizer) {
        self.generation = generation
        self.stabilizer = stabilizer
        latestVersion = nil
    }

    func invalidate(to generation: UInt64) {
        self.generation = generation
        latestVersion = nil
    }

    func resetStabilizer() {
        stabilizer.reset()
    }

    func prepare(_ partial: PartialTranscript) -> PartialTranscript? {
        let text = textProcessor.sanitize(
            textProcessor.normalize(partial.text), stage: .live)
        guard !text.isEmpty else { return nil }
        return PartialTranscript(
            text: text,
            sequenceNumber: partial.sequenceNumber,
            timestamp: partial.timestamp)
    }

    func makeRequest(
        from partial: PartialTranscript,
        generation requestedGeneration: UInt64,
        locale: Locale,
        applySnippets: (String, Locale) -> String,
        applyStableCommit: (StableCommitResult) -> Bool
    ) -> LiveInsertionRequest? {
        guard requestedGeneration == generation else { return nil }
        let stable = stabilizer.ingestPartial(partial.text)
        guard applyStableCommit(stable) else { return nil }

        let committedWithSnippets = applySnippets(stable.committedPrefix, locale)
        let mergedPatchText = textProcessor.sanitize(
            textProcessor.normalize(committedWithSnippets + stable.tail),
            stage: .live)
        let sequence = UInt64(max(partial.sequenceNumber, 0))
        let version = LiveInsertionVersion(
            generation: requestedGeneration,
            sequence: sequence)
        if latestVersion.map({
            $0.generation == requestedGeneration && $0.sequence >= version.sequence
        }) != true {
            latestVersion = version
        }
        return LiveInsertionRequest(
            generation: requestedGeneration,
            sequence: sequence,
            text: mergedPatchText)
    }
}
