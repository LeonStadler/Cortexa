import ASRCore
import Foundation
import SessionCore

public enum LiveTranscriptAdmissionPolicy {
    public static func shouldAcceptPartial(hasLockedTarget: Bool, speechActivityDetected: Bool) -> Bool {
        hasLockedTarget || speechActivityDetected
    }
}

/// Builds the versioned text request produced by an admitted ASR partial.
/// Callers serialize all methods alongside their authoritative session state.
public final class LiveTranscriptUpdateCoordinator {
    private var generation: UInt64 = 0
    private var transformer = LivePartialTransformer()
    private var latestVersion: LiveInsertionVersion?

    public init() {}

    public var currentVersion: LiveInsertionVersion? {
        latestVersion
    }

    public func configure(generation: UInt64, stabilizer: StreamingCommitStabilizer) {
        self.generation = generation
        transformer = LivePartialTransformer(stabilizer: stabilizer)
        latestVersion = nil
    }

    public func invalidate(to generation: UInt64) {
        self.generation = generation
        latestVersion = nil
    }

    public func resetStabilizer() {
        transformer.resetStabilizer()
    }

    public func prepare(_ partial: PartialTranscript) -> PartialTranscript? {
        transformer.prepare(partial)
    }

    public func makeRequest(
        from partial: PartialTranscript,
        generation requestedGeneration: UInt64,
        locale: Locale,
        applySnippets: (String, Locale) -> String,
        applyStableCommit: (StableCommitResult) -> Bool
    ) -> LiveInsertionRequest? {
        guard requestedGeneration == generation else { return nil }
        let stable = transformer.stabilize(partial)
        guard applyStableCommit(stable) else { return nil }

        let sequence = UInt64(max(partial.sequenceNumber, 0))
        let version = LiveInsertionVersion(
            generation: requestedGeneration,
            sequence: sequence)
        if latestVersion.map({
            $0.generation == requestedGeneration && $0.sequence >= version.sequence
        }) != true {
            latestVersion = version
        }
        return transformer.makeRequest(
            from: partial,
            stableCommit: stable,
            generation: requestedGeneration,
            locale: locale,
            applySnippets: applySnippets)
    }
}
