import Foundation

/// Fixed post-preflight start operations for one accepted dictation session.
struct DictationSessionStartOperations {
    let beginDurableJob: (EffectiveDictationAttempt) throws -> Void
    let ensureStartTaskActive: (UUID) throws -> Void
    let prepareStreamingTranscription: () throws -> Void
    let prepareAudioCapture: () async -> Void
    let mutePlayback: () -> Void
    let startAudioCapture: (UUID) throws -> Void
}

/// Runs the fixed sequence that transitions a prepared session into recording.
struct DictationSessionStartCoordinator {
    private let operations: DictationSessionStartOperations

    init(operations: DictationSessionStartOperations) {
        self.operations = operations
    }

    func start(attempt: EffectiveDictationAttempt) async throws {
        try operations.beginDurableJob(attempt)
        try operations.ensureStartTaskActive(attempt.sessionID)
        try operations.prepareStreamingTranscription()
        try operations.ensureStartTaskActive(attempt.sessionID)
        await operations.prepareAudioCapture()
        if attempt.options.muteMusicWhileDictating {
            operations.mutePlayback()
        }
        try operations.startAudioCapture(attempt.sessionID)
        try operations.ensureStartTaskActive(attempt.sessionID)
    }
}
