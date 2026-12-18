import ASRCore
import XCTest
@testable import AppShellSupport

private final class RecordedString: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    func set(_ value: String) { lock.lock(); defer { lock.unlock() }; stored = value }
    var value: String? { lock.lock(); defer { lock.unlock() }; return stored }
}

final class SpeechModelArtifactLocatorTests: XCTestCase {
    func testWhisperArtifactUsesResolvedRuntimeModelDirectory() throws {
        let whisperDirectory = URL(fileURLWithPath: "/tmp/cortexa-test/models", isDirectory: true)
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("The supplied runtime directory should be used."); return whisperDirectory },
            parakeetModelURLProvider: { _ in XCTFail("Parakeet locator should not run."); return whisperDirectory },
            nativeModelURLProvider: { _ in XCTFail("Native locator should not run."); return whisperDirectory })

        let artifact = try locator.resolve(
            for: makeDescriptor(
                id: "model",
                providerID: VoiceProviderID.whisperCpp.rawValue,
                runtimeID: "whisper.cpp",
                fileName: "base.bin"),
            modelFileName: "base-q5.bin",
            whisperModelsDirectoryURL: whisperDirectory)

        XCTAssertEqual(artifact, whisperDirectory.appendingPathComponent("base-q5.bin"))
    }

    func testManagedNeMoArtifactUsesItsInstalledModelProvider() throws {
        let expectedURL = URL(fileURLWithPath: "/tmp/cortexa-test/nemo/model.gguf")
        let requestedFileName = RecordedString()
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("Whisper runtime should not be resolved."); return expectedURL },
            parakeetModelURLProvider: { fileName in
                requestedFileName.set(fileName)
                return expectedURL
            },
            nativeModelURLProvider: { _ in XCTFail("Native locator should not run."); return expectedURL })

        let artifact = try locator.resolve(
            for: makeDescriptor(
                id: "model",
                providerID: "nemo-provider",
                runtimeID: "nemo-speech",
                fileName: "model.gguf"))

        XCTAssertEqual(artifact, expectedURL)
        XCTAssertEqual(requestedFileName.value, "model.gguf")
    }

    func testFluidArtifactUsesModelIDWithoutResolvingWhisperRuntime() throws {
        let expectedURL = URL(fileURLWithPath: "/tmp/cortexa-test/native/model.bundle", isDirectory: true)
        let requestedModelID = RecordedString()
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("Whisper runtime should not be resolved."); return expectedURL },
            parakeetModelURLProvider: { _ in XCTFail("Parakeet locator should not run."); return expectedURL },
            nativeModelURLProvider: { modelID in
                requestedModelID.set(modelID)
                return expectedURL
            })

        let artifact = try locator.resolve(
            for: makeDescriptor(
                id: "fermion.phonon2",
                providerID: "fluid-provider",
                runtimeID: "fluidAudio",
                fileName: nil))

        XCTAssertEqual(artifact, expectedURL)
        XCTAssertEqual(requestedModelID.value, "fermion.phonon2")
    }

    func testWhisperArtifactRequiresAnInstalledFileName() {
        let directory = URL(fileURLWithPath: "/tmp/cortexa-test/models", isDirectory: true)
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("Unknown runtime must not resolve Whisper paths."); return directory },
            parakeetModelURLProvider: { _ in XCTFail("Unknown runtime must not resolve NeMo paths."); return directory },
            nativeModelURLProvider: { _ in XCTFail("Unknown runtime must not resolve Fluid paths."); return directory })

        XCTAssertThrowsError(try locator.resolve(
            for: makeDescriptor(
                id: "model",
                providerID: VoiceProviderID.whisperCpp.rawValue,
                runtimeID: "whisper.cpp",
                fileName: nil))) { error in
                guard case SpeechModelArtifactLocatorError.missingModelFileName(modelID: "model") = error else {
                    return XCTFail("Expected a typed missing model filename error, got \(error).")
                }
            }
    }

    func testNeMoArtifactRequiresAnInstalledFileName() {
        let directory = URL(fileURLWithPath: "/tmp/cortexa-test/models", isDirectory: true)
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("Whisper runtime should not be resolved."); return directory },
            parakeetModelURLProvider: { _ in directory },
            nativeModelURLProvider: { _ in directory })

        XCTAssertThrowsError(try locator.resolve(
            for: makeDescriptor(
                id: "model",
                providerID: "nemo-provider",
                runtimeID: "nemo-speech",
                fileName: nil))) { error in
                    guard case SpeechModelArtifactLocatorError.missingModelFileName(modelID: "model") = error else {
                        return XCTFail("Expected a typed missing model filename error, got \(error).")
                    }
                }
    }

    func testUnknownRuntimeIsRejectedByTheSharedLocator() {
        let directory = URL(fileURLWithPath: "/tmp/cortexa-test/models", isDirectory: true)
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { directory },
            parakeetModelURLProvider: { _ in directory },
            nativeModelURLProvider: { _ in directory })

        XCTAssertThrowsError(try locator.resolve(
            for: makeDescriptor(
                id: "model",
                providerID: "unknown-provider",
                runtimeID: "new-engine",
                fileName: "model.bin"))) { error in
                    guard case ASREngineError.backendUnavailable(let reason) = error else {
                        return XCTFail("Expected a typed unsupported runtime error, got \(error).")
                    }
                    XCTAssertEqual(
                        reason,
                        "Das Speech-Runtime new-engine für Modell model wird nicht unterstützt.")
                }
    }

    func testMissingRuntimeIsRejectedWithoutResolvingAnyArtifactProvider() {
        let directory = URL(fileURLWithPath: "/tmp/cortexa-test/models", isDirectory: true)
        let locator = SpeechModelArtifactLocator(
            whisperModelsDirectoryProvider: { XCTFail("Whisper runtime should not be resolved."); return directory },
            parakeetModelURLProvider: { _ in XCTFail("Parakeet locator should not run."); return directory },
            nativeModelURLProvider: { _ in XCTFail("Native locator should not run."); return directory })

        XCTAssertThrowsError(try locator.resolve(
            for: makeDescriptor(
                id: "unregistered-model",
                providerID: "unknown-provider",
                runtimeID: nil,
                fileName: "model.bin"))) { error in
                    guard case ASREngineError.backendUnavailable(let reason) = error else {
                        return XCTFail("Expected a typed missing runtime error, got \(error).")
                    }
                    XCTAssertEqual(
                        reason,
                        "Für Speech-Modell unregistered-model ist keine lokale Runtime registriert.")
                }
    }

    private func makeDescriptor(
        id: String,
        providerID: String,
        runtimeID: String?,
        fileName: String?
    ) -> VoiceModelDescriptor {
        VoiceModelDescriptor(
            id: id,
            providerID: providerID,
            displayName: id,
            languageCode: nil,
            languageScope: .all,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "test",
            installState: .unavailable,
            localFileName: fileName,
            runtimeID: runtimeID)
    }
}
