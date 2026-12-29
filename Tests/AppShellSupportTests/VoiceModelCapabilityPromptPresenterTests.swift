import AppKit
import XCTest
@testable import AppShellSupport

final class VoiceModelCapabilityPromptPresenterTests: XCTestCase {
    func testModelSelectionMapsPrimaryResponseAndSelectedLanguage() {
        let response = VoiceModelCapabilityPromptPresenter.resolveModelSelection(
            modalResponse: .alertFirstButtonReturn,
            selectedModelID: "selected-model",
            selectedAlternativeID: nil,
            selectedLanguageCode: "de",
            hasAlternativeButton: false,
            shouldAutoResolve: true)

        XCTAssertEqual(
            response,
            .useSelectedModel(
                modelID: "selected-model",
                languageCode: "de",
                shouldAutoResolve: true))
    }

    func testModelSelectionMapsAlternativeOnlyToSecondButton() {
        let response = VoiceModelCapabilityPromptPresenter.resolveModelSelection(
            modalResponse: .alertSecondButtonReturn,
            selectedModelID: "selected-model",
            selectedAlternativeID: "alternative-model",
            selectedLanguageCode: "de",
            hasAlternativeButton: true,
            shouldAutoResolve: false)

        XCTAssertEqual(
            response,
            .useAlternative(modelID: "alternative-model", shouldAutoResolve: false))
    }

    func testModelSelectionCancelDoesNotReturnSuppressionChoice() {
        let response = VoiceModelCapabilityPromptPresenter.resolveModelSelection(
            modalResponse: .alertThirdButtonReturn,
            selectedModelID: "selected-model",
            selectedAlternativeID: "alternative-model",
            selectedLanguageCode: "de",
            hasAlternativeButton: true,
            shouldAutoResolve: true)

        XCTAssertEqual(response, .cancel)
    }

    func testModelSelectionRejectsUnmappedLanguageAndAlternativeResponses() {
        let missingLanguage = VoiceModelCapabilityPromptPresenter.resolveModelSelection(
            modalResponse: .alertFirstButtonReturn,
            selectedModelID: "selected-model",
            selectedAlternativeID: nil,
            selectedLanguageCode: nil,
            hasAlternativeButton: false,
            shouldAutoResolve: false)
        let unexpectedSecondButton = VoiceModelCapabilityPromptPresenter.resolveModelSelection(
            modalResponse: .alertSecondButtonReturn,
            selectedModelID: "selected-model",
            selectedAlternativeID: "alternative-model",
            selectedLanguageCode: "de",
            hasAlternativeButton: false,
            shouldAutoResolve: false)

        XCTAssertEqual(missingLanguage, .cancel)
        XCTAssertEqual(unexpectedSecondButton, .cancel)
    }

    func testCapabilityChangeMapsOnlyConfirmedPrimaryResponse() {
        let accepted = VoiceModelCapabilityPromptPresenter.resolveCapabilityChange(
            modalResponse: .alertFirstButtonReturn,
            selectedModelID: "candidate-model",
            shouldAutoResolve: true)
        let cancelled = VoiceModelCapabilityPromptPresenter.resolveCapabilityChange(
            modalResponse: .alertSecondButtonReturn,
            selectedModelID: "candidate-model",
            shouldAutoResolve: true)

        XCTAssertEqual(accepted, .apply(modelID: "candidate-model", shouldAutoResolve: true))
        XCTAssertEqual(cancelled, .cancel)
    }
}
