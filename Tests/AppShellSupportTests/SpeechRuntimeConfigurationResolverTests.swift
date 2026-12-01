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
            runtimeMode: .streaming,
            runtime: makeRuntime(defaultModelFileName: "ggml-base.bin"),
            availableModelFiles: ["ggml-base-q5_1.bin"])

        XCTAssertEqual(result.modelDescriptor.id, "whisper.nano")
        XCTAssertEqual(result.modelFileName, "ggml-base-q5_1.bin")
        XCTAssertEqual(result.asrConfiguration.modelID, "whisper.nano")
        XCTAssertEqual(result.asrConfiguration.languageHint, "de")
        XCTAssertEqual(result.asrConfiguration.translationMode, .original)
        XCTAssertEqual(result.asrConfiguration.latencyProfile, .streaming)
        XCTAssertEqual(result.modelDescriptor.runtime, .whisperCpp)
    }

    func testMissingRequestedAndDefaultModelsFallBackToInstalledCatalogModel() throws {
        let options = makeOptions(
            selectedModelID: "whisper.ultra",
            language: .german,
            translationOutput: .original,
            performance: .balanced)
        let parakeetFile = "parakeet-tdt-0.6b-v3.q8_0.gguf"
        let result = try resolver.resolve(
            options: options,
            runtimeMode: .finalize,
            runtime: makeRuntime(defaultModelFileName: "missing-default.bin"),
            availableModelFiles: [parakeetFile])

        XCTAssertEqual(result.modelDescriptor.id, "parakeet.multilingual")
        XCTAssertEqual(result.modelFileName, parakeetFile)
        XCTAssertEqual(result.asrConfiguration.modelID, "parakeet.multilingual")
        XCTAssertEqual(result.modelDescriptor.runtime, .nemoSpeech)
        XCTAssertEqual(result.asrConfiguration.translationMode, .original)
        XCTAssertEqual(result.asrConfiguration.latencyProfile, .quality)
    }

    func testNonTranslatingModelIgnoresEnglishTranslationRequest() throws {
        let options = makeOptions(
            selectedModelID: "whisper.nano.en",
            language: .english,
            translationOutput: .english,
            performance: .accurate)
        let result = try resolver.resolve(
            options: options,
            runtimeMode: .finalize,
            runtime: makeRuntime(defaultModelFileName: "ggml-base.bin"),
            availableModelFiles: ["ggml-base.en-q5_1.bin"])

        XCTAssertEqual(result.modelDescriptor.id, "whisper.nano.en")
        XCTAssertEqual(result.asrConfiguration.translationMode, .original)
        XCTAssertEqual(result.asrConfiguration.languageHint, "en")
        XCTAssertEqual(result.asrConfiguration.initialPrompt, "test prompt")
    }

    func testFluidAudioConfigurationUsesCatalogIdentityAndModeSpecificLatency() throws {
        let streamingOptions = makeOptions(
            selectedModelID: "moondream.parakeet-redux",
            language: .german,
            translationOutput: .english,
            performance: .accurate)
        let streaming = try resolver.resolveManagedModel(
            options: streamingOptions,
            runtimeMode: .streaming,
            expectedRuntime: .fluidAudio)

        XCTAssertEqual(streaming.modelDescriptor.runtime, .fluidAudio)
        XCTAssertEqual(streaming.modelFileName, streaming.modelDescriptor.localFileName)
        XCTAssertEqual(streaming.asrConfiguration.modelID, "moondream.parakeet-redux")
        XCTAssertEqual(streaming.asrConfiguration.languageHint, "de")
        XCTAssertNil(streaming.asrConfiguration.initialPrompt)
        XCTAssertEqual(streaming.asrConfiguration.translationMode, .original)
        XCTAssertEqual(streaming.asrConfiguration.latencyProfile, .streaming)

        let finalization = try resolver.resolveManagedModel(
            options: streamingOptions,
            runtimeMode: .finalize,
            expectedRuntime: .fluidAudio)

        XCTAssertEqual(finalization.asrConfiguration.latencyProfile, .quality)
        XCTAssertEqual(finalization.asrConfiguration.modelID, streaming.asrConfiguration.modelID)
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
                runtimeMode: .streaming,
                expectedRuntime: .fluidAudio)) { error in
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
            runtimeMode: .finalize,
            expectedRuntime: .nemoSpeech)

        XCTAssertEqual(resolution.modelDescriptor.runtime, .nemoSpeech)
        XCTAssertEqual(resolution.modelFileName, "parakeet-tdt-0.6b-v3.q8_0.gguf")
        XCTAssertEqual(resolution.asrConfiguration.modelID, "parakeet.multilingual")
        XCTAssertEqual(resolution.asrConfiguration.translationMode, .original)
        XCTAssertEqual(resolution.asrConfiguration.latencyProfile, .quality)
        XCTAssertNil(resolution.asrConfiguration.initialPrompt)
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

    func testBootstrapConfigurationUsesStableCatalogModelIdentity() {
        let configuration = resolver.bootstrapConfiguration(
            modelID: LocalVoiceModelCatalog.defaultModelID,
            threadCount: 4)

        XCTAssertEqual(configuration.modelID, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(configuration.latencyProfile, .streaming)
        XCTAssertEqual(configuration.threadCount, 4)
    }

    func testBootstrapPolicyPreparesOnlyWhisperCompatibleRuntimeFallbacks() {
        XCTAssertTrue(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .whisperCpp))
        XCTAssertFalse(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .fluidAudio))
        XCTAssertFalse(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .nemoSpeech))
        XCTAssertTrue(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: .unregistered))
        XCTAssertTrue(SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: nil))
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
