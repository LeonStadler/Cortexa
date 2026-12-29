import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationSpeechSessionPreparationCoordinatorTests: XCTestCase {
    func testInstalledFallbackCapabilitiesSelectFinalizeBeforeAttemptSnapshot() async throws {
        let sessionID = UUID()
        let options = makeOptions()
        let fallbackModel = VoiceModelDescriptor(
            id: "installed-non-streaming-fallback",
            providerID: "local",
            displayName: "Installed fallback",
            languageCode: "en",
            languageScope: .english,
            supportsTranslationToEnglish: false,
            supportsLiveTranscription: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "test",
            installState: .downloadable,
            localFileName: "fallback.bin",
            runtimeID: "nemo-speech")
        let resolvedModel = SpeechModelRuntimeResolution(
            sessionID: sessionID,
            options: options,
            artifact: SpeechModelArtifactResolution(
                modelDescriptor: fallbackModel,
                modelFileName: "fallback.bin",
                artifactURL: URL(fileURLWithPath: "/models/fallback.bin")),
            configurationPolicy: .managed,
            usesManagedRuntime: true,
            onPreparation: {})
        var steps: [String] = []
        var configuredMode: DictationMode?
        var acceptedMode: DictationMode?

        let coordinator = DictationSpeechSessionPreparationCoordinator(
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            operations: DictationSpeechSessionPreparationOperations(
                resolveModel: { receivedOptions, receivedSessionID in
                    XCTAssertEqual(receivedOptions.selectedVoiceModelID, "unavailable-requested-model")
                    XCTAssertEqual(receivedSessionID, sessionID)
                    steps.append("resolve-model")
                    return resolvedModel
                },
                ensureStartTaskActive: { receivedSessionID in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    steps.append("ensure-active")
                },
                acceptResolvedMode: { receivedSessionID, mode in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    acceptedMode = mode
                    steps.append("accept-\(mode)")
                },
                configureEngine: { receivedModel, mode, receivedSessionID in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    XCTAssertEqual(receivedModel.artifact.modelDescriptor.id, fallbackModel.id)
                    configuredMode = mode
                    steps.append("configure-\(mode)")
                    return SpeechEngineConfigurationResult(
                        resolvedModel: receivedModel,
                        asrConfiguration: ASRConfig(
                            languageHint: "en",
                            initialPrompt: nil,
                            translationMode: .original,
                            modelID: fallbackModel.id,
                            latencyProfile: .quality,
                            threadCount: 4,
                            beamSize: 1,
                            chunkMilliseconds: 280),
                        didPrepareEngine: true)
                },
                makeAttempt: { mode, receivedSessionID, speechConfiguration in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    steps.append("snapshot-attempt")
                    return EffectiveDictationAttemptFactory().make(
                        runtimeMode: mode,
                        speechConfiguration: speechConfiguration,
                        modelRevision: "fallback-revision",
                        aiModel: nil)
                }))

        let attempt = try await coordinator.prepare(
            options: options,
            sessionID: sessionID,
            accessibilityGranted: true)

        XCTAssertEqual(acceptedMode, .finalize)
        XCTAssertEqual(configuredMode, .finalize)
        XCTAssertEqual(attempt.runtimeMode, .finalize)
        XCTAssertEqual(attempt.sessionID, sessionID)
        XCTAssertEqual(
            attempt.speechConfiguration.resolvedModel.artifact.modelDescriptor.id,
            fallbackModel.id)
        XCTAssertEqual(attempt.configurationSnapshot.modelProviderID, fallbackModel.providerID)
        XCTAssertEqual(attempt.configurationSnapshot.modelID, fallbackModel.id)
        XCTAssertFalse(attempt.configurationSnapshot.translationEnabled)
        XCTAssertEqual(steps, [
            "resolve-model",
            "ensure-active",
            "accept-finalize",
            "configure-finalize",
            "ensure-active",
            "snapshot-attempt"
        ])
    }

    private func makeOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .english,
            performance: .balanced,
            selectedVoiceProviderID: "local",
            selectedVoiceModelID: "unavailable-requested-model",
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
    }
}
