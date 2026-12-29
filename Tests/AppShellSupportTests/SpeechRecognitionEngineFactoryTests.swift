import ASRCore
import FluidASRMac
import XCTest
@testable import AppShellSupport

final class SpeechRecognitionEngineFactoryTests: XCTestCase {
    func testFactoryUsesCatalogRuntimeMetadata() throws {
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

        XCTAssertTrue(try SpeechRecognitionEngineFactory.make(for: whisper) is WhisperCppEngine)
        XCTAssertTrue(try SpeechRecognitionEngineFactory.make(for: nemo) is NemoSpeechEngine)
        XCTAssertTrue(try SpeechRecognitionEngineFactory.make(for: phonon) is FluidSpeechEngine)
        XCTAssertTrue(try SpeechRecognitionEngineFactory.make(for: redux) is FluidSpeechEngine)
    }

    func testFactoryRejectsUnknownRuntime() {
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

        XCTAssertThrowsError(try SpeechRecognitionEngineFactory.make(for: model)) { error in
            guard case ASREngineError.backendUnavailable(let reason) = error else {
                return XCTFail("Expected a typed backendUnavailable error, got \(error)")
            }
            XCTAssertEqual(reason, "Das Speech-Runtime future-runtime für Modell future-model wird nicht unterstützt.")
        }
    }

    func testFactoryRejectsMissingRuntimeForNonWhisperProvider() {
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

        XCTAssertThrowsError(try SpeechRecognitionEngineFactory.make(for: model)) { error in
            guard case ASREngineError.backendUnavailable(let reason) = error else {
                return XCTFail("Expected a typed backendUnavailable error, got \(error)")
            }
            XCTAssertEqual(reason, "Für Speech-Modell unregistered-model ist keine lokale Runtime registriert.")
        }
    }
}
