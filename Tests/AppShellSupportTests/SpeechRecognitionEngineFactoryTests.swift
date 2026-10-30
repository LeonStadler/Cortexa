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

        XCTAssertThrowsError(try SpeechRecognitionEngineFactory.backend(for: model))
    }
}
