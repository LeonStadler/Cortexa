import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
import Foundation
import XCTest
@testable import AppShellSupport

final class SpeechRuntimeAdapterTests: XCTestCase {
    func testFluidAdapterResolvesManagedConfigurationAndNativeArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nativeModelURL = root.appendingPathComponent("fluid-model.mlmodelc")
        let registry = makeRegistry(
            modelsDirectoryURL: root,
            nativeModelURL: nativeModelURL,
            installedNemoModelURL: nil,
            prepareOperation: { XCTFail("Fluid resolution must not prepare the Whisper CLI."); throw CancellationError() })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "fermion.phonon2"),
            runtimeMode: .streaming,
            requestedModelID: "fermion.phonon2"))

        XCTAssertEqual(preparation.resolution.modelDescriptor.runtime, .fluidAudio)
        XCTAssertEqual(preparation.resolution.asrConfiguration.modelID, "fermion.phonon2")
        XCTAssertEqual(preparation.resolution.asrConfiguration.languageHint, "en")
        XCTAssertEqual(preparation.modelURL, nativeModelURL)
        XCTAssertTrue(preparation.usesManagedRuntime)
    }

    func testInstalledNemoAdapterResolvesItsModelWithoutWhisperCLI() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nemoModelURL = root.appendingPathComponent("parakeet.gguf")
        try Data().write(to: nemoModelURL)
        let registry = makeRegistry(
            modelsDirectoryURL: root,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: nemoModelURL,
            prepareOperation: { XCTFail("Installed NeMo must not prepare the Whisper CLI."); throw CancellationError() })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "parakeet.multilingual"),
            runtimeMode: .finalize,
            requestedModelID: "parakeet.multilingual"))

        XCTAssertEqual(preparation.resolution.modelDescriptor.runtime, .nemoSpeech)
        XCTAssertEqual(preparation.resolution.asrConfiguration.modelID, "parakeet.multilingual")
        XCTAssertEqual(preparation.resolution.asrConfiguration.languageHint, "en")
        XCTAssertEqual(preparation.modelURL, nemoModelURL)
        XCTAssertTrue(preparation.usesManagedRuntime)
    }

    func testUninstalledNemoFallsBackToWhisperCLIResolution() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let missingNemoURL = root.appendingPathComponent("missing-parakeet.gguf")
        let registry = makeRegistry(
            modelsDirectoryURL: modelsDirectoryURL,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: missingNemoURL,
            prepareOperation: { self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "parakeet.multilingual"),
            runtimeMode: .streaming,
            requestedModelID: "parakeet.multilingual"))

        XCTAssertEqual(preparation.resolution.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(preparation.resolution.modelDescriptor.runtime, .whisperCpp)
        XCTAssertEqual(preparation.resolution.asrConfiguration.modelID, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(preparation.modelURL, modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        XCTAssertFalse(preparation.usesManagedRuntime)
    }

    func testWhisperAdapterResolvesInstalledModelAndArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let registry = makeRegistry(
            modelsDirectoryURL: modelsDirectoryURL,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: nil,
            prepareOperation: { self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: LocalVoiceModelCatalog.defaultModelID),
            runtimeMode: .streaming,
            requestedModelID: LocalVoiceModelCatalog.defaultModelID))

        XCTAssertEqual(preparation.resolution.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(preparation.resolution.modelDescriptor.runtime, .whisperCpp)
        XCTAssertEqual(preparation.resolution.asrConfiguration.languageHint, "en")
        XCTAssertEqual(preparation.modelURL, modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        XCTAssertFalse(preparation.usesManagedRuntime)
    }

    func testUnknownAndUnregisteredRuntimesResolveThroughWhisperFallback() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let registry = makeRegistry(
            modelsDirectoryURL: modelsDirectoryURL,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: nil,
            prepareOperation: { self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })
        let unsupportedModel = VoiceModelDescriptor(
            id: "unknown-runtime-model",
            providerID: "future-provider",
            displayName: "Unknown runtime",
            languageCode: nil,
            languageScope: .all,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "unknown",
            installState: .unavailable,
            runtimeID: "future-runtime")
        let unregisteredModel = VoiceModelDescriptor(
            id: "unregistered-runtime-model",
            providerID: "future-provider",
            displayName: "Unregistered runtime",
            languageCode: nil,
            languageScope: .all,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "unknown",
            installState: .unavailable)

        for selectedModel in [unsupportedModel, unregisteredModel] {
            let preparation = try await registry.resolve(SpeechModelRuntimeAdapterRequest(
                options: makeOptions(modelID: selectedModel.id),
                runtimeMode: .streaming,
                sessionID: UUID(),
                requestedModel: selectedModel))

            XCTAssertEqual(preparation.resolution.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
            XCTAssertEqual(preparation.resolution.modelDescriptor.runtime, .whisperCpp)
            XCTAssertEqual(preparation.modelURL, modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
            XCTAssertFalse(preparation.usesManagedRuntime)
        }
    }

    private func makeRegistry(
        modelsDirectoryURL: URL,
        nativeModelURL: URL,
        installedNemoModelURL: URL?,
        prepareOperation: @escaping BundledWhisperCLIRuntimeCoordinator.PrepareOperation
    ) -> SpeechModelRuntimeAdapterRegistry {
        SpeechModelRuntimeAdapterRegistry(
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            artifactLocator: SpeechModelArtifactLocator(
                whisperModelsDirectoryProvider: { modelsDirectoryURL },
                parakeetModelURLProvider: { _ in
                    installedNemoModelURL ?? modelsDirectoryURL.appendingPathComponent("missing-parakeet.gguf")
                },
                nativeModelURLProvider: { _ in nativeModelURL }),
            bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator(
                prepareOperation: prepareOperation),
            installedNemoModelURLProvider: { _ in installedNemoModelURL },
            publishStatus: { _, _ in },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })
    }

    private func request(
        options: DictationStartOptions,
        runtimeMode: DictationMode,
        requestedModelID: String
    ) -> SpeechModelRuntimeAdapterRequest {
        SpeechModelRuntimeAdapterRequest(
            options: options,
            runtimeMode: runtimeMode,
            sessionID: UUID(),
            requestedModel: LocalVoiceModelCatalog.model(
                id: requestedModelID,
                includeParakeet: true))
    }

    private func makeOptions(modelID: String) -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: VoiceProviderID.whisperCpp.rawValue,
            selectedVoiceModelID: modelID,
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
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("speech-runtime-adapters-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        return directoryURL
    }

    private func makeWhisperRuntime(modelsDirectoryURL: URL) -> InstalledWhisperRuntime {
        InstalledWhisperRuntime(
            rootDirectoryURL: modelsDirectoryURL.deletingLastPathComponent(),
            cliURL: modelsDirectoryURL.deletingLastPathComponent().appendingPathComponent("whisper-cli"),
            modelsDirectoryURL: modelsDirectoryURL,
            availableModelFileNames: ["ggml-base.bin"],
            defaultModelFileName: "ggml-base.bin",
            manifest: nil)
    }
}
