import Foundation

/// Fixed post-preflight start operations for one accepted dictation session.
struct DictationSessionStartOperations {
    let beginDurableJob: (UUID, DictationStartOptions, DictationMode) throws -> Void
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

    func start(
        sessionID: UUID,
        options: DictationStartOptions,
        runtimeMode: DictationMode
    ) async throws {
        try operations.beginDurableJob(sessionID, options, runtimeMode)
        try operations.ensureStartTaskActive(sessionID)
        try operations.prepareStreamingTranscription()
        try operations.ensureStartTaskActive(sessionID)
        await operations.prepareAudioCapture()
        if options.muteMusicWhileDictating {
            operations.mutePlayback()
        }
        try operations.startAudioCapture(sessionID)
        try operations.ensureStartTaskActive(sessionID)
    }
}
