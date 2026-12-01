import ASRCore
import AudioCore
import Foundation
import SessionCore

/// Owns the live audio path from capture chunks through journaling, preprocessing, and ASR.
final class DictationAudioIngestionCoordinator: @unchecked Sendable {
    typealias AudioConfigurationProvider = () -> AudioProcessingConfiguration
    typealias EngineProvider = () throws -> any SpeechRecognitionEngine
    typealias SessionEventHandler = (SessionEvent, UUID) -> SessionEventDisposition
    typealias AbortHandler = @Sendable (String, UUID) async -> Void

    private let captureCoordinator: AudioCaptureSessionCoordinator
    private let audioJournalStore: any DictationAudioJournalControlling
    private let audioProcessingCoordinator: DictationAudioProcessingCoordinator
    private let sessionState: SynchronizedSessionState
    private let audioConfigurationProvider: AudioConfigurationProvider
    private let engineProvider: EngineProvider
    private let sessionEventHandler: SessionEventHandler
    private let abortHandler: AbortHandler

    init(
        captureCoordinator: AudioCaptureSessionCoordinator,
        audioJournalStore: any DictationAudioJournalControlling,
        audioProcessingCoordinator: DictationAudioProcessingCoordinator,
        sessionState: SynchronizedSessionState,
        audioConfigurationProvider: @escaping AudioConfigurationProvider,
        engineProvider: @escaping EngineProvider,
        sessionEventHandler: @escaping SessionEventHandler,
        abortHandler: @escaping AbortHandler
    ) {
        self.captureCoordinator = captureCoordinator
        self.audioJournalStore = audioJournalStore
        self.audioProcessingCoordinator = audioProcessingCoordinator
        self.sessionState = sessionState
        self.audioConfigurationProvider = audioConfigurationProvider
        self.engineProvider = engineProvider
        self.sessionEventHandler = sessionEventHandler
        self.abortHandler = abortHandler
    }

    func start(sessionID: UUID) throws {
        let sampleBudget = PCMJournalSampleBudget(maximumSamples: 16_000)
        try captureCoordinator.start(
            sampleBudget: sampleBudget,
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
                    _ = self.sessionEventHandler(
                        .audioInterrupted(sessionID: sessionID, reason: reason),
                        sessionID)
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
            guard sessionEventHandler(.audioChunk(sessionID: sessionID), sessionID) == .applied else {
                return
            }
            try engineProvider().pushAudioPCM16kMono(
                processed.samples,
                frameCount: processed.samples.count)
        } catch {
            _ = sessionEventHandler(
                .audioInterrupted(sessionID: sessionID, reason: error.localizedDescription),
                sessionID)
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
