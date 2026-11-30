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
        XCTAssertEqual(result.asrConfiguration.backend, .whisperCpp)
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
        XCTAssertEqual(result.asrConfiguration.backend, .nemoSpeech)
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
    }

    func testBootstrapConfigurationUsesStableCatalogModelIdentity() {
        let configuration = resolver.bootstrapConfiguration(
            modelID: LocalVoiceModelCatalog.defaultModelID,
            threadCount: 4)

        XCTAssertEqual(configuration.modelID, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(configuration.backend, .whisperCpp)
        XCTAssertEqual(configuration.latencyProfile, .streaming)
        XCTAssertEqual(configuration.threadCount, 4)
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
