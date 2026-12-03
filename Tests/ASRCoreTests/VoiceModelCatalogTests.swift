#if canImport(XCTest)
import XCTest
@testable import ASRCore

final class VoiceModelCatalogTests: XCTestCase {
    func testRuntimeClassificationPreservesLegacyAndUnknownCatalogValues() {
        let whisperWithoutRuntime = model(
            id: "legacy-whisper", providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: nil)
        let explicitWhisper = model(
            id: "whisper", providerID: "future-provider", runtimeID: "whisper.cpp")
        let fluid = model(
            id: "fluid", providerID: VoiceProviderID.fermionPhonon.rawValue,
            runtimeID: "fluidAudio")
        let nemo = model(
            id: "nemo", providerID: VoiceProviderID.nvidiaParakeet.rawValue,
            runtimeID: "nemo-speech")
        let unregistered = model(
            id: "unregistered", providerID: "future-provider", runtimeID: nil)
        let unsupported = model(
            id: "future", providerID: "future-provider", runtimeID: "future-runtime")

        XCTAssertEqual(whisperWithoutRuntime.runtime, .whisperCpp)
        XCTAssertEqual(explicitWhisper.runtime, .whisperCpp)
        XCTAssertEqual(fluid.runtime, .fluidAudio)
        XCTAssertEqual(nemo.runtime, .nemoSpeech)
        XCTAssertEqual(unregistered.runtime, .unregistered)
        XCTAssertEqual(unsupported.runtime, .unsupported("future-runtime"))
    }

    func testRuntimeClassificationDoesNotChangePersistedDescriptorShape() throws {
        let descriptor = model(
            id: "legacy-whisper", providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: "whisper.cpp")
        let encoded = try JSONEncoder().encode(descriptor)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])

        XCTAssertNil(object["runtime"])
        XCTAssertEqual(object["runtimeID"] as? String, "whisper.cpp")
        let decoded = try JSONDecoder().decode(VoiceModelDescriptor.self, from: encoded)
        XCTAssertEqual(decoded.runtimeID, descriptor.runtimeID)
        XCTAssertEqual(decoded.runtime, .whisperCpp)
    }

    func testInitialPromptCapabilityIsModelSpecificAndBackwardCompatible() throws {
        let legacyWhisper = model(
            id: "legacy-whisper", providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: "whisper.cpp")
        let promptUnsupportedWhisper = VoiceModelDescriptor(
            id: "whisper-without-prompt",
            providerID: VoiceProviderID.whisperCpp.rawValue,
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

        XCTAssertTrue(legacyWhisper.supportsInitialPrompt)
        XCTAssertFalse(promptUnsupportedWhisper.supportsInitialPrompt)
        XCTAssertTrue(futureRuntimeWithPrompt.supportsInitialPrompt)

        let legacyData = try JSONEncoder().encode(legacyWhisper)
        var legacyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        legacyObject.removeValue(forKey: "supportsInitialPromptOverride")
        let decodedLegacyData = try JSONSerialization.data(withJSONObject: legacyObject)
        let decodedLegacy = try JSONDecoder().decode(VoiceModelDescriptor.self, from: decodedLegacyData)
        XCTAssertTrue(decodedLegacy.supportsInitialPrompt)

        let explicitData = try JSONEncoder().encode(promptUnsupportedWhisper)
        let decodedExplicit = try JSONDecoder().decode(VoiceModelDescriptor.self, from: explicitData)
        XCTAssertFalse(decodedExplicit.supportsInitialPrompt)
    }

    private func model(id: String, providerID: String, runtimeID: String?) -> VoiceModelDescriptor {
        VoiceModelDescriptor(
            id: id, providerID: providerID, displayName: id, languageCode: nil,
            languageScope: .all, supportsTranslationToEnglish: false,
            speedScore: 1, accuracyScore: 1, sizeLabel: "unknown",
            installState: .unavailable, runtimeID: runtimeID)
    }

    func testDefaultSelectionUsesRequiredFirstRunStandardModel() {
        XCTAssertEqual(LocalVoiceModelCatalog.defaultProviderID, VoiceProviderID.whisperCpp.rawValue)
        XCTAssertEqual(LocalVoiceModelCatalog.defaultModelID, "whisper.standard")

        let defaultModel = LocalVoiceModelCatalog.model(id: LocalVoiceModelCatalog.defaultModelID)
        XCTAssertEqual(defaultModel?.displayName, "Standard")
        XCTAssertEqual(defaultModel?.localFileName, "ggml-base.bin")
        XCTAssertEqual(defaultModel?.installState, .requiredFirstRun)
        XCTAssertEqual(defaultModel?.expectedDownloadBytes, LocalVoiceModelCatalog.defaultModelExpectedBytes)
    }

    func testProModelSizeMatchesExpectedDownloadBytes() {
        let proModel = LocalVoiceModelCatalog.model(id: "whisper.pro")
        XCTAssertEqual(proModel?.expectedDownloadBytes, LocalVoiceModelCatalog.proModelExpectedBytes)
        XCTAssertEqual(proModel?.sizeLabel, LocalVoiceModelCatalog.formattedDownloadSize(LocalVoiceModelCatalog.proModelExpectedBytes))
    }

    func testEnglishSpecificModelsDisableTranslation() {
        let model = LocalVoiceModelCatalog.model(id: "whisper.pro.en")

        XCTAssertEqual(model?.languageCode, "en")
        XCTAssertFalse(model?.supportsTranslationToEnglish ?? true)
    }

    func testParakeetProviderRemainsVisibleButUnavailableWithoutLocalBinary() {
        let providers = LocalVoiceModelCatalog.availableProviders(parakeetBinaryURL: nil)
        let parakeet = providers.first(where: { $0.id == VoiceProviderID.nvidiaParakeet.rawValue })
        XCTAssertNotNil(parakeet)
        XCTAssertFalse(parakeet?.isAvailable ?? true)
    }

    func testParakeetProviderIsVisibleWithExecutableRuntime() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("nemo-speech")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let providers = LocalVoiceModelCatalog.availableProviders(parakeetBinaryURL: executable)
        XCTAssertTrue(providers.contains(where: { $0.id == VoiceProviderID.nvidiaParakeet.rawValue }))
    }

    func testParakeetTDTModelIsMultilingualAndOfflineOnly() {
        let model = LocalVoiceModelCatalog.model(id: "parakeet.multilingual")
        XCTAssertEqual(model?.providerID, VoiceProviderID.nvidiaParakeet.rawValue)
        XCTAssertEqual(model?.languageScope, .multilingual)
        XCTAssertFalse(model?.supportsTranslationToEnglish ?? true)
        XCTAssertFalse(model?.supportsLiveTranscription ?? true)
        XCTAssertTrue(model?.supportsAutomaticLanguageDetection ?? false)
        XCTAssertFalse(model?.supportsLanguageSelection ?? true)
        XCTAssertEqual(model?.localFileName, "parakeet-tdt-0.6b-v3.q8_0.gguf")
        XCTAssertEqual(model?.expectedDownloadBytes, LocalVoiceModelCatalog.parakeetExpectedBytes)
        XCTAssertEqual(model?.supportedLanguageCodes?.count, 25)
        XCTAssertEqual(model?.installState, .downloadable)
        XCTAssertEqual(model?.runtimeID, "nemo-speech")
    }

    func testLanguageCapabilityResolutionUsesCatalogRules() throws {
        let germanWhisper = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "whisper.nano"))
        let englishWhisper = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "whisper.nano.en"))
        let redux = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "moondream.parakeet-redux"))
        let nemo = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "parakeet.multilingual"))

        XCTAssertTrue(germanWhisper.supports(languageCode: "de"))
        XCTAssertTrue(germanWhisper.supports(languageCode: "auto"))
        XCTAssertFalse(englishWhisper.supports(languageCode: "de"))
        XCTAssertTrue(englishWhisper.supports(languageCode: "en"))
        XCTAssertTrue(redux.supports(languageCode: "de"))
        XCTAssertTrue(redux.supports(languageCode: "auto"))
        XCTAssertTrue(nemo.supports(languageCode: "de"))
        XCTAssertTrue(nemo.supports(languageCode: "auto"))
    }
}
#endif
