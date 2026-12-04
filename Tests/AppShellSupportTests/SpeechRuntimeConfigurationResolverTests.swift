import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
import XCTest
@testable import AppShellSupport

final class SpeechRuntimeConfigurationResolverTests: XCTestCase {
    private let resolver = SpeechRuntimeConfigurationResolver(
        capabilityProfiler: CapabilityProfiler())

    func testIncompatibleEnglishSelectionUsesInstalledSameProviderLanguageModel() throws {
        let options = makeOptions(
            selectedModelID: "whisper.nano.en",
            language: .german,
            translationOutput: .original,
            performance: .fast)
        let result = try resolver.resolve(
            options: options,
            runtime: makeRuntime(defaultModelFileName: "ggml-base.bin"),
            availableModelFiles: ["ggml-base-q5_1.bin"])
        let configuration = resolver.configure(
            selection: result,
            options: options,
            runtimeMode: .streaming,
            policy: .whisperCLI)

        XCTAssertEqual(result.modelDescriptor.id, "whisper.nano")
        XCTAssertEqual(result.modelFileName, "ggml-base-q5_1.bin")
        XCTAssertEqual(configuration.asrConfiguration.modelID, "whisper.nano")
        XCTAssertEqual(configuration.asrConfiguration.languageHint, "de")
        XCTAssertEqual(configuration.asrConfiguration.translationMode, .original)
        XCTAssertEqual(configuration.asrConfiguration.latencyProfile, .streaming)
        XCTAssertEqual(result.modelDescriptor.runtime, .whisperCpp)
    }

    func testInstalledFallbackCapabilitiesSelectFinalizeAndPersistEffectiveModel() throws {
        let options = makeOptions(
            selectedModelID: "whisper.ultra",
            language: .german,
            translationOutput: .original,
            performance: .balanced)
        let parakeetFile = "parakeet-tdt-0.6b-v3.q8_0.gguf"
        let result = try resolver.resolve(
            options: options,
            runtime: makeRuntime(defaultModelFileName: "missing-default.bin"),
            availableModelFiles: [parakeetFile])
        let effectiveMode = resolver.effectiveMode(
            requestedMode: options.mode,
            model: result.modelDescriptor,
            accessibilityGranted: true)
        let configuration = resolver.configure(
            selection: result,
            options: options,
            runtimeMode: effectiveMode,
            policy: .whisperCLI)
        let sessionID = UUID()
        let resolvedModel = SpeechModelRuntimeResolution(
            sessionID: sessionID,
            options: options,
            artifact: SpeechModelArtifactResolution(
                modelDescriptor: result.modelDescriptor,
                modelFileName: result.modelFileName,
                artifactURL: URL(fileURLWithPath: "/models/\(parakeetFile)")),
            configurationPolicy: .whisperCLI,
            usesManagedRuntime: false,
            onPreparation: {})
        let effectiveAttempt = EffectiveDictationAttemptFactory().make(
            runtimeMode: effectiveMode,
            speechConfiguration: SpeechEngineConfigurationResult(
                resolvedModel: resolvedModel,
                asrConfiguration: configuration.asrConfiguration,
                didPrepareEngine: true),
            modelRevision: "parakeet-revision-1",
            aiModel: nil)

        XCTAssertEqual(result.modelDescriptor.id, "parakeet.multilingual")
        XCTAssertEqual(result.modelFileName, parakeetFile)
        XCTAssertFalse(result.modelDescriptor.supportsLiveTranscription)
        XCTAssertEqual(effectiveMode, .finalize)
        XCTAssertEqual(configuration.asrConfiguration.modelID, "parakeet.multilingual")
        XCTAssertEqual(result.modelDescriptor.runtime, .nemoSpeech)
        XCTAssertEqual(configuration.asrConfiguration.translationMode, .original)
        XCTAssertEqual(configuration.asrConfiguration.latencyProfile, .quality)
        XCTAssertEqual(effectiveAttempt.runtimeMode, .finalize)
        XCTAssertEqual(effectiveAttempt.configurationSnapshot.modelProviderID, result.modelDescriptor.providerID)
        XCTAssertEqual(effectiveAttempt.configurationSnapshot.modelID, "parakeet.multilingual")
        XCTAssertEqual(effectiveAttempt.configurationSnapshot.modelRevision, "parakeet-revision-1")
    }

    func testNonTranslatingModelIgnoresEnglishTranslationRequest() throws {
        let options = makeOptions(
            selectedModelID: "whisper.nano.en",
            language: .english,
            translationOutput: .english,
            performance: .accurate)
        let result = try resolver.resolve(
            options: options,
            runtime: makeRuntime(defaultModelFileName: "ggml-base.bin"),
            availableModelFiles: ["ggml-base.en-q5_1.bin"])
        let configuration = resolver.configure(
            selection: result,
            options: options,
            runtimeMode: .finalize,
            policy: .whisperCLI)

        XCTAssertEqual(result.modelDescriptor.id, "whisper.nano.en")
        XCTAssertEqual(configuration.asrConfiguration.translationMode, .original)
        XCTAssertEqual(configuration.asrConfiguration.languageHint, "en")
        XCTAssertEqual(configuration.asrConfiguration.initialPrompt, "test prompt")
    }

    func testFluidAudioConfigurationUsesCatalogIdentityAndModeSpecificLatency() throws {
        let streamingOptions = makeOptions(
            selectedModelID: "moondream.parakeet-redux",
            language: .german,
            translationOutput: .english,
            performance: .accurate)
        let streaming = try resolver.resolveManagedModel(
            options: streamingOptions,
            expectedRuntime: .fluidAudio,
            unavailableModelIDs: [])
        let streamingConfiguration = resolver.configure(
            selection: streaming,
            options: streamingOptions,
            runtimeMode: .streaming,
            policy: .managed)

        XCTAssertEqual(streaming.modelDescriptor.runtime, .fluidAudio)
        XCTAssertEqual(streaming.modelFileName, streaming.modelDescriptor.localFileName)
        XCTAssertEqual(streamingConfiguration.asrConfiguration.modelID, "moondream.parakeet-redux")
        XCTAssertEqual(streamingConfiguration.asrConfiguration.languageHint, "de")
        XCTAssertNil(streamingConfiguration.asrConfiguration.initialPrompt)
        XCTAssertEqual(streamingConfiguration.asrConfiguration.translationMode, .original)
        XCTAssertEqual(streamingConfiguration.asrConfiguration.latencyProfile, .streaming)

        let finalization = try resolver.resolveManagedModel(
            options: streamingOptions,
            expectedRuntime: .fluidAudio,
            unavailableModelIDs: [])
        let finalizationConfiguration = resolver.configure(
            selection: finalization,
            options: streamingOptions,
            runtimeMode: .finalize,
            policy: .managed)

        XCTAssertEqual(finalizationConfiguration.asrConfiguration.latencyProfile, .quality)
        XCTAssertEqual(finalizationConfiguration.asrConfiguration.modelID, streaming.modelDescriptor.id)
    }

    func testFluidAudioConfigurationRejectsUnsupportedLanguage() {
        let options = makeOptions(
            selectedModelID: "fermion.phonon2",
            language: .german,
            translationOutput: .original,
            performance: .auto)

        XCTAssertThrowsError(
            try resolver.resolveManagedModel(
                options: options,
                expectedRuntime: .fluidAudio,
                unavailableModelIDs: [])) { error in
                guard let asrError = error as? ASREngineError,
                      case .backendUnavailable(let reason) = asrError else {
                    XCTFail("Expected an unsupported-language ASR error.")
                    return
                }
                XCTAssertEqual(
                    reason,
                    "Choose a supported language or explicitly select another installed model.")
            }
    }

    func testNemoSpeechConfigurationUsesManagedModelIdentity() throws {
        let options = makeOptions(
            selectedModelID: "parakeet.multilingual",
            language: .german,
            translationOutput: .english,
            performance: .accurate)

        let resolution = try resolver.resolveManagedModel(
            options: options,
            expectedRuntime: .nemoSpeech,
            unavailableModelIDs: [])
        let configuration = resolver.configure(
            selection: resolution,
            options: options,
            runtimeMode: .finalize,
            policy: .managed)

        XCTAssertEqual(resolution.modelDescriptor.runtime, .nemoSpeech)
        XCTAssertEqual(resolution.modelFileName, "parakeet-tdt-0.6b-v3.q8_0.gguf")
        XCTAssertEqual(configuration.asrConfiguration.modelID, "parakeet.multilingual")
        XCTAssertEqual(configuration.asrConfiguration.translationMode, .original)
        XCTAssertEqual(configuration.asrConfiguration.latencyProfile, .quality)
        XCTAssertNil(configuration.asrConfiguration.initialPrompt)
        XCTAssertNil(configuration.asrConfiguration.whisperDecodingOptions)
    }

    func testEveryCatalogModelProjectsOnlyItsSupportedASROptions() {
        for descriptor in LocalVoiceModelCatalog.availableModels(includeParakeet: true) {
            let projected = SpeechRuntimeOptionProjection.resolve(
                for: descriptor,
                translationOutput: .english,
                initialPrompt: "Cortexa vocabulary")

            XCTAssertEqual(
                projected.translationMode,
                descriptor.supportsTranslationToEnglish ? .toEnglish : .original,
                "Unexpected translation projection for \(descriptor.id)")
            XCTAssertEqual(
                projected.initialPrompt,
                descriptor.supportsInitialPrompt ? "Cortexa vocabulary" : nil,
                "Unexpected prompt projection for \(descriptor.id)")
        }
    }

    func testInitialPromptProjectionUsesModelCapabilityOverrides() {
        let whisperWithoutPrompt = VoiceModelDescriptor(
            id: "whisper-no-prompt",
            providerID: "whisper",
            displayName: "Whisper without prompt support",
            languageCode: nil,
            languageScope: .all,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "unknown",
            installState: .unavailable,
            runtimeID: "whisper.cpp",
            supportsInitialPrompt: false)
        let futureRuntimeWithPrompt = VoiceModelDescriptor(
            id: "future-model",
            providerID: "future-provider",
            displayName: "Future model",
            languageCode: nil,
            languageScope: .all,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "unknown",
            installState: .unavailable,
            runtimeID: "future-runtime",
            supportsInitialPrompt: true)

        XCTAssertNil(SpeechRuntimeOptionProjection.resolve(
            for: whisperWithoutPrompt,
            translationOutput: .original,
            initialPrompt: "Cortexa vocabulary").initialPrompt)
        XCTAssertEqual(SpeechRuntimeOptionProjection.resolve(
            for: futureRuntimeWithPrompt,
            translationOutput: .original,
            initialPrompt: "Cortexa vocabulary").initialPrompt, "Cortexa vocabulary")
    }

    func testBootstrapConfigurationUsesStableCatalogModelIdentity() {
        let configuration = resolver.bootstrapConfiguration(
            modelID: LocalVoiceModelCatalog.defaultModelID,
            threadCount: 4)

        XCTAssertEqual(configuration.modelID, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(configuration.latencyProfile, .streaming)
        XCTAssertEqual(configuration.whisperDecodingOptions?.threadCount, 4)
    }

    func testBootstrapPolicyPreparesOnlyWhisperCompatibleRuntimeFallbacks() {
        XCTAssertTrue(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .whisperCpp))
        XCTAssertFalse(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .fluidAudio))
        XCTAssertFalse(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .nemoSpeech))
        XCTAssertFalse(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .unregistered))
        XCTAssertFalse(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .unsupported("future-runtime")))
        XCTAssertTrue(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: nil))
    }

    func testEffectiveModeUsesResolvedModelLiveTranscriptionCapability() throws {
        let liveModel = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "whisper.nano"))
        let finalizeOnlyModel = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: "parakeet.multilingual", includeParakeet: true))

        XCTAssertEqual(
            resolver.effectiveMode(
                requestedMode: .streaming,
                model: liveModel,
                accessibilityGranted: true),
            .streaming)
        XCTAssertEqual(
            resolver.effectiveMode(
                requestedMode: .streaming,
                model: finalizeOnlyModel,
                accessibilityGranted: true),
            .finalize)
        XCTAssertEqual(
            resolver.effectiveMode(
                requestedMode: .streaming,
                model: liveModel,
                accessibilityGranted: false),
            .finalize)
    }

    private func makeRuntime(defaultModelFileName: String) -> InstalledWhisperRuntime {
        InstalledWhisperRuntime(
            rootDirectoryURL: URL(fileURLWithPath: "/tmp/cortexa-runtime"),
            cliURL: URL(fileURLWithPath: "/tmp/cortexa-runtime/whisper-cli"),
            modelsDirectoryURL: URL(fileURLWithPath: "/tmp/cortexa-runtime/models"),
            availableModelFileNames: [],
            defaultModelFileName: defaultModelFileName,
            manifest: nil)
    }

    private func makeOptions(
        selectedModelID: String,
        language: DictationLanguage,
        translationOutput: TranslationOutputMode,
        performance: DictationPerformance
    ) -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: language,
            translationOutput: translationOutput,
            performance: performance,
            selectedVoiceProviderID: VoiceProviderID.whisperCpp.rawValue,
            selectedVoiceModelID: selectedModelID,
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: true,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: "test prompt",
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }
}
