import Foundation

/// Fixed post-preflight start operations for one accepted dictation session.
struct DictationSessionStartOperations {
    let beginDurableJob: (EffectiveDictationAttempt) throws -> Void
    let ensureStartTaskActive: (UUID) throws -> Void
    let prepareStreamingTranscription: (UUID) throws -> Void
    let prepareAudioCapture: () async -> Void
    let mutePlayback: () -> Void
    let startAudioCapture: (UUID) throws -> Void
}

struct DictationSessionStartTaskOperations {
    let sessionAcceptsStartTask: (UUID) -> Bool
    let waitForJournalFinish: () async -> Void
    let requestMicrophonePermission: () async -> Bool
    let finishPermissionInteraction: () -> Void
    let publishDebug: (String) -> Void
    let publishDiagnostic: (String) -> Void
    let applyMicrophonePermissionDenied: (UUID) -> Bool
    let publishMicrophonePermissionDeniedStatus: (UUID) -> Void
    let requestAccessibilityPermission: (Bool) -> Bool
    let prepareSpeechSession: (DictationStartOptions, UUID, Bool) async throws -> EffectiveDictationAttempt
    let prepareTextTarget: (UUID, DictationStartOptions, Bool) throws -> Void
    let prepareRuntimeSession: (EffectiveDictationAttempt) throws -> Void
    let markRecordingStarted: (UUID) -> Bool
    let publishRecordingStarted: (EffectiveDictationAttempt) -> Void
    let finishJournal: (UUID) -> Void
    let finishCaptureStart: (UUID) -> Void
    let sessionIsCurrent: (UUID) -> Bool
    let stopAudioCapture: () async throws -> Void
    let markInterrupted: (UUID) throws -> Void
    let cleanupSession: (UUID) async -> Bool
    let abortStart: (UUID, String) async -> Void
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
        try operations.prepareStreamingTranscription(attempt.sessionID)
        try operations.ensureStartTaskActive(attempt.sessionID)
        await operations.prepareAudioCapture()
        try operations.ensureStartTaskActive(attempt.sessionID)
        if attempt.options.muteMusicWhileDictating {
            operations.mutePlayback()
        }
        try operations.startAudioCapture(attempt.sessionID)
        try operations.ensureStartTaskActive(attempt.sessionID)
    }

    func runStartTask(
        sessionID: UUID,
        options: DictationStartOptions,
        reprocessTask: Task<Void, Error>?,
        taskOperations: DictationSessionStartTaskOperations
    ) async {
        defer { taskOperations.finishCaptureStart(sessionID) }
        guard canContinueStartTask(sessionID, taskOperations: taskOperations) else {
            taskOperations.finishJournal(sessionID)
            return
        }

        if let reprocessTask {
            do {
                try await reprocessTask.value
            } catch is CancellationError {
                // Foreground dictation deliberately cancels background reprocessing.
            } catch {
                taskOperations.publishDiagnostic(
                    "Hintergrund-Wiederverarbeitung wurde vor dem Diktat nicht abgeschlossen: \(error.localizedDescription)")
            }
        }

        await taskOperations.waitForJournalFinish()
        guard canContinueStartTask(sessionID, taskOperations: taskOperations) else {
            taskOperations.finishJournal(sessionID)
            return
        }

        let microphoneGranted = await taskOperations.requestMicrophonePermission()
        guard canContinueStartTask(sessionID, taskOperations: taskOperations) else {
            taskOperations.finishJournal(sessionID)
            return
        }

        taskOperations.finishPermissionInteraction()
        taskOperations.publishDebug("permissions.microphone granted=\(microphoneGranted)")
        guard microphoneGranted else {
            guard taskOperations.applyMicrophonePermissionDenied(sessionID) else { return }
            taskOperations.publishMicrophonePermissionDeniedStatus(sessionID)
            taskOperations.publishDiagnostic(
                DictationRuntimeError.microphonePermissionDenied.localizedDescription)
            _ = await taskOperations.cleanupSession(sessionID)
            return
        }

        do {
            let requiresDirectInsertion = options.mode == .streaming
                || options.finalResultDeliveryMode == .insert
                || options.simulateKeypresses
            let accessibilityGranted = taskOperations.requestAccessibilityPermission(requiresDirectInsertion)
            taskOperations.finishPermissionInteraction()
            let attempt = try await taskOperations.prepareSpeechSession(
                options,
                sessionID,
                accessibilityGranted)
            try operations.ensureStartTaskActive(sessionID)
            try taskOperations.prepareTextTarget(sessionID, options, accessibilityGranted)
            try taskOperations.prepareRuntimeSession(attempt)
            try operations.ensureStartTaskActive(sessionID)
            try await start(attempt: attempt)

            let modeName = attempt.runtimeMode == .streaming ? "streaming" : "finalize"
            taskOperations.publishDebug("dictation.start.ready effectiveMode=\(modeName)")
            guard taskOperations.markRecordingStarted(sessionID) else { throw CancellationError() }
            taskOperations.publishRecordingStarted(attempt)
        } catch is CancellationError {
            await handleCancellation(sessionID, taskOperations: taskOperations)
        } catch {
            await taskOperations.abortStart(
                sessionID,
                "Start failed: \(error.localizedDescription)")
        }
    }

    private func canContinueStartTask(
        _ sessionID: UUID,
        taskOperations: DictationSessionStartTaskOperations
    ) -> Bool {
        !Task.isCancelled && taskOperations.sessionAcceptsStartTask(sessionID)
    }

    private func handleCancellation(
        _ sessionID: UUID,
        taskOperations: DictationSessionStartTaskOperations
    ) async {
        guard taskOperations.sessionIsCurrent(sessionID) else {
            taskOperations.finishJournal(sessionID)
            return
        }

        do {
            try await taskOperations.stopAudioCapture()
        } catch {
            taskOperations.publishDiagnostic(
                "Audioaufnahme konnte beim Abbruch nicht vollständig abgeschlossen werden: \(error.localizedDescription)")
        }
        do {
            try taskOperations.markInterrupted(sessionID)
        } catch {
            taskOperations.publishDiagnostic(
                "Abbruchstatus konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
        _ = await taskOperations.cleanupSession(sessionID)
        taskOperations.finishJournal(sessionID)
    }
}
