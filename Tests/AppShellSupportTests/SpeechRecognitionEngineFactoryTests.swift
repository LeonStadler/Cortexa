import ASRCore
import XCTest
@testable import AppShellSupport

final class SpeechRecognitionEngineFactoryTests: XCTestCase {
    func testBackendResolutionUsesCatalogRuntimeMetadata() throws {
        let whisper = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "whisper.standard"))
        let nemo = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: "parakeet.multilingual", includeParakeet: true)
        )
        let phonon = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: "fermion.phonon2", includeParakeet: true)
        )
        let redux = try XCTUnwrap(
            LocalVoiceModelCatalog.model(id: "moondream.parakeet-redux", includeParakeet: true)
        )

        XCTAssertEqual(try SpeechRecognitionEngineFactory.backend(for: whisper), .whisperCpp)
        XCTAssertEqual(try SpeechRecognitionEngineFactory.backend(for: nemo), .nemoSpeech)
        XCTAssertEqual(try SpeechRecognitionEngineFactory.backend(for: phonon), .fluidAudio)
        XCTAssertEqual(try SpeechRecognitionEngineFactory.backend(for: redux), .fluidAudio)
    }

    func testFactoryUsesDedicatedNeMoAdapter() {
        XCTAssertTrue(SpeechRecognitionEngineFactory.make(for: .nemoSpeech) is NemoSpeechEngine)
        XCTAssertTrue(SpeechRecognitionEngineFactory.make(for: .whisperCpp) is WhisperCppEngine)
    }

    func testBackendResolutionRejectsUnknownRuntime() {
        let model = VoiceModelDescriptor(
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
            runtimeID: "future-runtime"
        )

        XCTAssertThrowsError(try SpeechRecognitionEngineFactory.backend(for: model)) { error in
            guard case ASREngineError.backendUnavailable(let reason) = error else {
                return XCTFail("Expected a typed backendUnavailable error, got \(error)")
            }
            XCTAssertEqual(reason, "Das Speech-Runtime future-runtime für Modell future-model wird nicht unterstützt.")
        }
    }

    func testBackendResolutionRejectsMissingRuntimeForNonWhisperProvider() {
        let model = VoiceModelDescriptor(
            id: "unregistered-model",
            providerID: "future-provider",
            displayName: "Unregistered model",
            languageCode: nil,
            languageScope: .all,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "unknown",
            installState: .unavailable
        )

        XCTAssertThrowsError(try SpeechRecognitionEngineFactory.backend(for: model)) { error in
            guard case ASREngineError.backendUnavailable(let reason) = error else {
                return XCTFail("Expected a typed backendUnavailable error, got \(error)")
            }
            XCTAssertEqual(reason, "Für Speech-Modell unregistered-model ist keine lokale Runtime registriert.")
        }
    }
}
