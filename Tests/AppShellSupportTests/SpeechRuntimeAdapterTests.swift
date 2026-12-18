import AIProcessingCore
import ASRCore
import AudioCore
import CapabilityCore
import Foundation
import XCTest
@testable import AppShellSupport

final class SpeechRuntimeAdapterTests: XCTestCase {
    func testInstalledRevisionReadsTheAlreadyResolvedArtifactURL() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelURL = root.appendingPathComponent("ggml-base.bin")
        try Data().write(to: modelURL)
        let descriptor = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID))
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("The supplied model directory should be used."); return root },
            parakeetModelURLProvider: { _ in XCTFail("NeMo artifact lookup must not run."); return modelURL },
            nativeModelURLProvider: { _ in XCTFail("Fluid artifact lookup must not run."); return modelURL })
        let resolvedArtifact = try locator.resolveArtifact(
            for: descriptor,
            modelFileName: modelURL.lastPathComponent,
            whisperModelsDirectoryURL: root)
        let provenance = VoiceModelArtifactProvenance(
            modelID: descriptor.id,
            runtimeID: descriptor.runtimeID ?? "whisper.cpp",
            repository: "example/model",
            revision: "resolved-revision",
            runtimeVersion: nil)
        try VoiceModelArtifactProvenanceStore.write(
            provenance,
            for: modelURL,
            isDirectory: false)

        XCTAssertEqual(resolvedArtifact.artifactURL, modelURL)
        XCTAssertEqual(
            try locator.installedRevision(for: resolvedArtifact),
            provenance.snapshotRevision)
    }

    func testInstalledNemoRevisionReadsProvenanceForResolvedArtifact() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelURL = root.appendingPathComponent("parakeet.gguf")
        try Data().write(to: modelURL)
        let descriptor = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: "parakeet.multilingual"))
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: {
                XCTFail("The supplied model directory should be used.")
                return root
            },
            parakeetModelURLProvider: { _ in modelURL },
            nativeModelURLProvider: {
                _ in
                XCTFail("Fluid artifact lookup must not run.")
                return root
            })
        let resolvedArtifact = try locator.resolveArtifact(
            for: descriptor,
            modelFileName: modelURL.lastPathComponent,
            whisperModelsDirectoryURL: root)
        let provenance = VoiceModelArtifactProvenance(
            modelID: descriptor.id,
            runtimeID: descriptor.runtimeID ?? "nemo-speech",
            repository: "example/parakeet",
            revision: "nemo-revision-4",
            runtimeVersion: "0.1.0")
        try VoiceModelArtifactProvenanceStore.write(
            provenance,
            for: modelURL,
            isDirectory: false)

        XCTAssertEqual(resolvedArtifact.artifactURL, modelURL)
        XCTAssertEqual(
            try locator.installedRevision(for: resolvedArtifact),
            provenance.snapshotRevision)
    }

    func testInstalledFluidRevisionReadsProvenanceForResolvedBundle() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelURL = root.appendingPathComponent("phonon-2-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: modelURL, withIntermediateDirectories: true)
        let descriptor = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: "fermion.phonon2"))
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: {
                XCTFail("The supplied model directory should be used.")
                return root
            },
            parakeetModelURLProvider: {
                _ in
                XCTFail("NeMo artifact lookup must not run.")
                return root
            },
            nativeModelURLProvider: { _ in modelURL })
        let resolvedArtifact = try locator.resolveArtifact(
            for: descriptor,
            modelFileName: nil,
            whisperModelsDirectoryURL: root)
        let provenance = VoiceModelArtifactProvenance(
            modelID: descriptor.id,
            runtimeID: descriptor.runtimeID ?? "fluidAudio",
            repository: "example/phonon-2",
            revision: "fluid-revision-9",
            runtimeVersion: "fluid-test-runtime")
        try VoiceModelArtifactProvenanceStore.write(
            provenance,
            for: modelURL,
            isDirectory: true)

        XCTAssertEqual(resolvedArtifact.artifactURL, modelURL)
        XCTAssertEqual(
            try locator.installedRevision(for: resolvedArtifact),
            provenance.snapshotRevision)
    }

    func testFluidAdapterResolvesManagedModelAndNativeArtifact() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nativeModelURL = root.appendingPathComponent("fluid-model.mlmodelc")
        let registry = makeRegistry(
            modelsDirectoryURL: root,
            nativeModelURL: nativeModelURL,
            installedNemoModelURL: nil,
            nemoRuntimeAvailable: true,
            prepareOperation: { XCTFail("Fluid resolution must not prepare the Whisper CLI."); throw CancellationError() })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "fermion.phonon2"),
            requestedModelID: "fermion.phonon2"))

        XCTAssertEqual(preparation.artifact.modelDescriptor.runtime, .fluidAudio)
        XCTAssertEqual(preparation.artifact.modelDescriptor.id, "fermion.phonon2")
        XCTAssertEqual(preparation.artifact.artifactURL, nativeModelURL)
        XCTAssertTrue(preparation.usesManagedRuntime)
    }

    func testInstalledNemoAdapterResolvesItsModelWithoutWhisperCLI() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nemoModelURL = root.appendingPathComponent("parakeet-tdt-0.6b-v3.q8_0.gguf")
        try Data().write(to: nemoModelURL)
        let registry = makeRegistry(
            modelsDirectoryURL: root,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: nemoModelURL,
            nemoRuntimeAvailable: true,
            prepareOperation: { XCTFail("Installed NeMo must not prepare the Whisper CLI."); throw CancellationError() })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "parakeet.multilingual"),
            requestedModelID: "parakeet.multilingual"))

        XCTAssertEqual(preparation.artifact.modelDescriptor.runtime, .nemoSpeech)
        XCTAssertEqual(preparation.artifact.modelDescriptor.id, "parakeet.multilingual")
        XCTAssertEqual(preparation.artifact.artifactURL, nemoModelURL)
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
            nemoRuntimeAvailable: true,
            prepareOperation: { Self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "parakeet.multilingual"),
            requestedModelID: "parakeet.multilingual"))

        XCTAssertEqual(preparation.artifact.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(preparation.artifact.modelDescriptor.runtime, .whisperCpp)
        XCTAssertEqual(preparation.artifact.artifactURL, modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        XCTAssertFalse(preparation.usesManagedRuntime)
    }

    func testInstalledNemoModelFallsBackWhenItsRuntimeIsNoLongerAvailable() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let installedNemoURL = root.appendingPathComponent("parakeet-tdt-0.6b-v3.q8_0.gguf")
        try Data().write(to: installedNemoURL)
        let registry = makeRegistry(
            modelsDirectoryURL: modelsDirectoryURL,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: installedNemoURL,
            nemoRuntimeAvailable: false,
            prepareOperation: { Self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: "parakeet.multilingual"),
            requestedModelID: "parakeet.multilingual"))

        XCTAssertEqual(preparation.artifact.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(preparation.artifact.modelDescriptor.runtime, .whisperCpp)
        XCTAssertEqual(
            preparation.artifact.artifactURL,
            modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
    }

    func testNemoArtifactLocationFailureDoesNotBecomeAWhisperFallback() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let runtime = Self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL)
        let registry = SpeechModelRuntimeAdapterRegistry(
            configurationResolver: SpeechRuntimeConfigurationResolver(
                capabilityProfiler: CapabilityProfiler()),
            artifactLocator: SpeechModelArtifactLocator(
                whisperModelsDirectoryProvider: { modelsDirectoryURL },
                parakeetModelURLProvider: { _ in throw TestArtifactLocationError.unavailable },
                nativeModelURLProvider: { _ in root.appendingPathComponent("unused-fluid-model") }),
            bundledRuntimeCoordinator: BundledWhisperCLIRuntimeCoordinator(
                prepareOperation: { runtime }),
            installedNemoModelURLProvider: { _ in root.appendingPathComponent("parakeet.gguf") },
            nemoRuntimeIsAvailable: { true },
            publishStatus: { _, _ in },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })

        do {
            _ = try await registry.resolve(request(
                options: makeOptions(modelID: "parakeet.multilingual"),
                requestedModelID: "parakeet.multilingual"))
            XCTFail("An artifact-location error must be reported instead of falling back to Whisper.")
        } catch {
            XCTAssertTrue(error is TestArtifactLocationError)
        }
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
            nemoRuntimeAvailable: true,
            prepareOperation: { Self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })

        let preparation = try await registry.resolve(request(
            options: makeOptions(modelID: LocalVoiceModelCatalog.defaultModelID),
            requestedModelID: LocalVoiceModelCatalog.defaultModelID))

        XCTAssertEqual(preparation.artifact.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(preparation.artifact.modelDescriptor.runtime, .whisperCpp)
        XCTAssertEqual(preparation.artifact.artifactURL, modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        XCTAssertFalse(preparation.usesManagedRuntime)
    }

    func testWhisperSelectionBeingRemovedResolvesInstalledFallbackCapabilities() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let registry = makeRegistry(
            modelsDirectoryURL: modelsDirectoryURL,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: nil,
            nemoRuntimeAvailable: true,
            prepareOperation: { Self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })
        let options = makeOptions(modelID: "whisper.pro")
        let request = SpeechModelRuntimeAdapterRequest(
            options: options,
            sessionID: UUID(),
            requestedModel: LocalVoiceModelCatalog.model(id: "whisper.pro", includeParakeet: true),
            unavailableModelIDs: ["whisper.pro"])

        let resolution = try await registry.resolve(request)
        let configuration = registry.configure(resolvedModel: resolution, runtimeMode: .streaming)

        XCTAssertEqual(resolution.artifact.modelDescriptor.id, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(configuration.asrConfiguration.modelID, LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(
            resolution.artifact.artifactURL,
            modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
    }

    func testUnknownAndUnregisteredRuntimesFailInsteadOfUsingWhisperFallback() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsDirectoryURL = root.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: modelsDirectoryURL.appendingPathComponent("ggml-base.bin"))
        let registry = makeRegistry(
            modelsDirectoryURL: modelsDirectoryURL,
            nativeModelURL: root.appendingPathComponent("unused-fluid-model"),
            installedNemoModelURL: nil,
            nemoRuntimeAvailable: true,
            prepareOperation: { Self.makeWhisperRuntime(modelsDirectoryURL: modelsDirectoryURL) })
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
            do {
                _ = try await registry.resolve(SpeechModelRuntimeAdapterRequest(
                    options: makeOptions(modelID: selectedModel.id),
                    sessionID: UUID(),
                    requestedModel: selectedModel,
                    unavailableModelIDs: []))
                XCTFail("Unknown runtime \(selectedModel.runtimeID ?? "nil") must not use Whisper.")
            } catch let error as ASREngineError {
                guard case .backendUnavailable = error else {
                    return XCTFail("Expected a typed unavailable-backend error, got \(error).")
                }
            }
        }
    }

    private func makeRegistry(
        modelsDirectoryURL: URL,
        nativeModelURL: URL,
        installedNemoModelURL: URL?,
        nemoRuntimeAvailable: Bool,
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
            nemoRuntimeIsAvailable: { nemoRuntimeAvailable },
            publishStatus: { _, _ in },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })
    }

    private func request(
        options: DictationStartOptions,
        requestedModelID: String
    ) -> SpeechModelRuntimeAdapterRequest {
        request(options: options, requestedModelID: requestedModelID, unavailableModelIDs: [])
    }

    private func request(
        options: DictationStartOptions,
        requestedModelID: String,
        unavailableModelIDs: Set<String>
    ) -> SpeechModelRuntimeAdapterRequest {
        SpeechModelRuntimeAdapterRequest(
            options: options,
            sessionID: UUID(),
            requestedModel: LocalVoiceModelCatalog.model(
                id: requestedModelID,
                includeParakeet: true),
            unavailableModelIDs: unavailableModelIDs)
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

    private static func makeWhisperRuntime(modelsDirectoryURL: URL) -> InstalledWhisperRuntime {
        InstalledWhisperRuntime(
            rootDirectoryURL: modelsDirectoryURL.deletingLastPathComponent(),
            cliURL: modelsDirectoryURL.deletingLastPathComponent().appendingPathComponent("whisper-cli"),
            modelsDirectoryURL: modelsDirectoryURL,
            availableModelFileNames: ["ggml-base.bin"],
            defaultModelFileName: "ggml-base.bin",
            manifest: nil)
    }
}

private enum TestArtifactLocationError: Error {
    case unavailable
}
