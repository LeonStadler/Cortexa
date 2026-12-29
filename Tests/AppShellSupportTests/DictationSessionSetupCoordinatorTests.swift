import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationSessionSetupCoordinatorTests: XCTestCase {
    func testCurrentAttemptInstallsContextThenResetsAndConfiguresInOrder() throws {
        let sessionID = UUID()
        let owner = DictationSessionOwner()
        _ = owner.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        let attempt = makeAttempt(sessionID: sessionID)
        let trace = SessionSetupTrace()
        let coordinator = makeCoordinator(
            owner: owner,
            trace: trace,
            expectedSessionID: sessionID)

        try coordinator.prepare(attempt: attempt)

        XCTAssertEqual(
            trace.steps,
            ["reset-paused-players", "reset-audio-analysis", "configure-transcript-stabilizer"])
        XCTAssertEqual(owner.context(for: sessionID)?.attempt.sessionID, attempt.sessionID)
    }

    func testStaleAttemptThrowsWithoutInstallingOrRunningAnyEffects() {
        let activeSessionID = UUID()
        let owner = DictationSessionOwner()
        _ = owner.handle(.startRequested(sessionID: activeSessionID, mode: .streamingInsert))
        let staleAttempt = makeAttempt(sessionID: UUID())
        let trace = SessionSetupTrace()
        let coordinator = makeCoordinator(
            owner: owner,
            trace: trace,
            expectedSessionID: activeSessionID)

        XCTAssertThrowsError(try coordinator.prepare(attempt: staleAttempt)) { error in
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertTrue(trace.steps.isEmpty)
        XCTAssertNil(owner.context(for: staleAttempt.sessionID))
        XCTAssertEqual(owner.snapshot().sessionID, activeSessionID)
    }

    private func makeCoordinator(
        owner: DictationSessionOwner,
        trace: SessionSetupTrace,
        expectedSessionID: UUID
    ) -> DictationSessionSetupCoordinator {
        DictationSessionSetupCoordinator(
            sessionLock: NSLock(),
            sessionState: owner,
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            operations: DictationSessionSetupOperations(
                resetPausedPlayers: { trace.steps.append("reset-paused-players") },
                resetAudioAnalysis: { trace.steps.append("reset-audio-analysis") },
                configureTranscriptStabilizer: { _ in
                    XCTAssertEqual(
                        owner.context(for: expectedSessionID)?.sessionID,
                        expectedSessionID)
                    trace.steps.append("configure-transcript-stabilizer")
                }))
    }

    private func makeAttempt(sessionID: UUID) -> EffectiveDictationAttempt {
        let options = DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: "provider",
            selectedVoiceModelID: "model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration())
        let model = VoiceModelDescriptor(
            id: "test-model",
            providerID: "test-provider",
            displayName: "Test model",
            languageCode: "en",
            languageScope: .english,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "test",
            installState: .bundled,
            localFileName: "test-model.bin",
            runtimeID: "whisper.cpp")
        let resolution = SpeechModelRuntimeResolution(
            sessionID: sessionID,
            options: options,
            artifact: SpeechModelArtifactResolution(
                modelDescriptor: model,
                modelFileName: "test-model.bin",
                artifactURL: URL(fileURLWithPath: "/models/test-model.bin")),
            configurationPolicy: .whisperCLI,
            usesManagedRuntime: false,
            onPreparation: {})
        return EffectiveDictationAttemptFactory().make(
            runtimeMode: .streaming,
            speechConfiguration: SpeechEngineConfigurationResult(
                resolvedModel: resolution,
                asrConfiguration: ASRConfig(
                    languageHint: "en",
                    initialPrompt: nil,
                    translationMode: .original,
                    modelID: model.id,
                    latencyProfile: .streaming,
                    threadCount: 4,
                    beamSize: 1,
                    chunkMilliseconds: 280),
                didPrepareEngine: true),
            modelRevision: nil,
            aiModel: nil)
    }
}

private final class SessionSetupTrace {
    var steps: [String] = []
}
