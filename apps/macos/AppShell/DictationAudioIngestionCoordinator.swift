import ASRCore
import AudioCore
import Foundation
import SessionCore

/// Owns the live audio path from capture chunks through journaling, preprocessing, and ASR.
final class DictationAudioIngestionCoordinator: @unchecked Sendable {
    typealias AudioConfigurationProvider = () -> AudioProcessingConfiguration
    typealias EngineProvider = () throws -> any SpeechRecognitionEngine
    typealias AbortHandler = @Sendable (String, UUID) async -> Void

    private let captureCoordinator: AudioCaptureSessionCoordinator
    private let audioJournalStore: any DictationAudioJournalControlling
    private let audioProcessingCoordinator: DictationAudioProcessingCoordinator
    private let sessionState: DictationSessionOwner
    private let audioConfigurationProvider: AudioConfigurationProvider
    private let engineProvider: EngineProvider
    private let abortHandler: AbortHandler
    private let engineLock = NSLock()
    private var boundEngine: (sessionID: UUID, engine: any SpeechRecognitionEngine)?
    private var engineDrain: Task<Void, Never>?

    init(
        captureCoordinator: AudioCaptureSessionCoordinator,
        audioJournalStore: any DictationAudioJournalControlling,
        audioProcessingCoordinator: DictationAudioProcessingCoordinator,
        sessionState: DictationSessionOwner,
        audioConfigurationProvider: @escaping AudioConfigurationProvider,
        engineProvider: @escaping EngineProvider,
        abortHandler: @escaping AbortHandler
    ) {
        self.captureCoordinator = captureCoordinator
        self.audioJournalStore = audioJournalStore
        self.audioProcessingCoordinator = audioProcessingCoordinator
        self.sessionState = sessionState
        self.audioConfigurationProvider = audioConfigurationProvider
        self.engineProvider = engineProvider
        self.abortHandler = abortHandler
    }

    /// Bind once before starting the stream. Model selection changes cannot redirect an
    /// existing session's audio or final transcription to a different engine.
    func prepareStreaming(sessionID: UUID) throws {
        let engine = try engineProvider()
        try engineLock.withLock {
            guard boundEngine == nil else { throw ASREngineError.engineAlreadyRunning }
            try engine.startStreamingForFileTranscription()
            boundEngine = (sessionID, engine)
        }
    }

    func engine(for sessionID: UUID) throws -> any SpeechRecognitionEngine {
        try engineLock.withLock {
            guard let boundEngine, boundEngine.sessionID == sessionID, engineDrain == nil else {
                throw CancellationError()
            }
            return boundEngine.engine
        }
    }

    /// Keep ownership while draining so a new session cannot reuse the engine early.
    func cancelStreaming(sessionID: UUID) async {
        let task = engineLock.withLock { () -> Task<Void, Never>? in
            guard let boundEngine, boundEngine.sessionID == sessionID else { return nil }
            if let engineDrain { return engineDrain }
            let task = Task { [self] in
                await boundEngine.engine.cancelStreamingAndWait()
                engineLock.withLock {
                    if self.boundEngine?.sessionID == sessionID {
                        self.boundEngine = nil
                        engineDrain = nil
                    }
                }
            }
            engineDrain = task
            return task
        }
        await task?.value
    }

    func invalidateStreaming(sessionID: UUID) {
        engineLock.withLock {
            guard let boundEngine, boundEngine.sessionID == sessionID else { return }
            boundEngine.engine.cancelStreaming()
        }
    }

    func start(sessionID: UUID, permit: AudioCaptureStartPermit) throws {
        let sampleBudget = PCMJournalSampleBudget(maximumSamples: 16_000)
        try captureCoordinator.start(
            sampleBudget: sampleBudget,
            permit: permit,
            sessionID: sessionID,
            handleChunk: { [weak self] queuedChunk in
                guard let self else { return }
                guard self.sessionState.snapshot().sessionID == sessionID else {
                    sampleBudget.fail()
                    return
                }
                self.handleAudioSamples(queuedChunk.pcm16kMonoFloat, sessionID: sessionID, sampleBudget: sampleBudget)
            },
            onOverflow: { [weak self] in
                self?.scheduleAbort("Audioverarbeitung ist überlastet.", sessionID: sessionID)
            },
            onInvalidChunk: { [weak self] in
                self?.scheduleAbort(
                    "Die Audioaufnahme lieferte einen ungültigen normalisierten Audioblock.",
                    sessionID: sessionID)
            },
            onInterruption: { [weak self] event in
                guard let self else { return }
                let reason = self.reason(for: event)
                Task { [weak self] in
                    guard let self else { return }
                    _ = self.sessionState.interruptAudio(sessionID: sessionID, reason: reason)
                    await self.abortHandler("Audioaufnahme fehlgeschlagen: \(reason)", sessionID)
                }
            })
    }

    func stop() throws {
        try captureCoordinator.stop()
    }

    func stopAndDrain() async throws {
        try await captureCoordinator.stopAndDrain()
    }

    private func handleAudioSamples(
        _ audioSamples: [Float],
        sessionID: UUID,
        sampleBudget: PCMJournalSampleBudget
    ) {
        let sessionSnapshot = sessionState.snapshot()
        guard sessionSnapshot.sessionID == sessionID else {
            sampleBudget.fail()
            return
        }
        guard !audioSamples.isEmpty else { return }

        if audioJournalStore.isAudioJournalOpen {
            do {
                try audioJournalStore.appendAudio(
                    sessionID: sessionID,
                    samples: audioSamples,
                    sampleBudget: sampleBudget)
            } catch {
                sampleBudget.fail()
                scheduleAbort(
                    "Audio journal could not accept captured audio: \(error.localizedDescription)",
                    sessionID: sessionID)
                return
            }
        } else {
            sampleBudget.fail()
            scheduleAbort("Audio journal is unavailable for the active capture session.", sessionID: sessionID)
            return
        }

        guard sessionSnapshot.state.isRunning,
              let processed = audioProcessingCoordinator.process(
                audioSamples,
                configuration: audioConfigurationProvider()),
              !processed.wasSilenceSuppressed
        else { return }

        do {
            guard sessionState.recordAudioChunk(sessionID: sessionID) == .applied else {
                return
            }
            try engine(for: sessionID).pushAudioPCM16kMono(
                processed.samples,
                frameCount: processed.samples.count)
        } catch {
            _ = sessionState.interruptAudio(sessionID: sessionID, reason: error.localizedDescription)
            scheduleAbort("Audio push failed: \(error.localizedDescription)", sessionID: sessionID)
        }
    }

    private func scheduleAbort(_ reason: String, sessionID: UUID) {
        Task { [abortHandler] in
            await abortHandler(reason, sessionID)
        }
    }

    private func reason(for event: AudioInterruptionEvent) -> String {
        switch event {
        case .began(let message): message
        case .ended: "Audioaufnahme wurde unterbrochen."
        case .routeChanged(let message): message
        }
    }
}
