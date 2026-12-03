import Foundation
import SessionCore

struct DictationSessionSetupOperations {
    let resetPausedPlayers: () -> Void
    let resetAudioAnalysis: () -> Void
    let configureTranscriptStabilizer: (StreamingCommitStabilizer) -> Void
}

/// Installs the admitted attempt and resets session-scoped runtime state atomically.
struct DictationSessionSetupCoordinator {
    private let sessionLock: NSLock
    private let sessionState: DictationSessionOwner
    private let configurationResolver: SpeechRuntimeConfigurationResolver
    private let operations: DictationSessionSetupOperations

    init(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        configurationResolver: SpeechRuntimeConfigurationResolver,
        operations: DictationSessionSetupOperations
    ) {
        self.sessionLock = sessionLock
        self.sessionState = sessionState
        self.configurationResolver = configurationResolver
        self.operations = operations
    }

    func prepare(attempt: EffectiveDictationAttempt) throws {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        guard sessionState.snapshot().sessionID == attempt.sessionID else {
            throw CancellationError()
        }

        sessionState.install(ActiveDictationSessionContext(attempt: attempt))
        operations.resetPausedPlayers()
        operations.resetAudioAnalysis()
        operations.configureTranscriptStabilizer(
            configurationResolver.makeStreamingCommitStabilizer(
                for: attempt.options,
                runtimeMode: attempt.runtimeMode))
    }
}
