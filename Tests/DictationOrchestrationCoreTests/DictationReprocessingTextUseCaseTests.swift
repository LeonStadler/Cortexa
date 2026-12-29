import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import SnippetCore
import XCTest

final class DictationReprocessingTextUseCaseTests: XCTestCase {
    func testUsesSavedProviderAndModelAppliesSnippetsAndKeepsContextNil() async throws {
        let recorder = ReprocessingRequestRecorder()
        let provider = ReprocessingTestProvider(
            providerID: "saved-provider",
            modelID: "saved-model",
            availability: .available,
            result: "KI-Ergebnis",
            failure: nil,
            recorder: recorder)
        let service = AIProcessingService(providers: [provider])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())
        let input = makeInput(
            locale: Locale(identifier: "de_DE"),
            snippetRules: [SnippetRule(trigger: "cortexa", replacement: "Cortexa")],
            dictionaryTerms: ["Cortexa"],
            selectedProviderID: "saved-provider",
            selectedModelID: "saved-model")

        let result = await useCase.process(
            text: "Hallo cortexa",
            input: input,
            aiService: service)
        let request = await recorder.request()

        XCTAssertEqual(result.transcript, "KI-Ergebnis")
        XCTAssertEqual(result.outcome, .processed(text: "KI-Ergebnis", modelID: "saved-model"))
        XCTAssertNil(result.aiUnavailableReason)
        XCTAssertEqual(request?.text, "Hallo Cortexa")
        XCTAssertNil(request?.appContextText)
        XCTAssertEqual(request?.dictionaryTerms, ["Cortexa"])
        XCTAssertEqual(request?.stage, .final)
    }

    func testMissingSavedModelSkipsProviderAndReturnsExactUnavailableReason() async {
        let recorder = ReprocessingRequestRecorder()
        let service = AIProcessingService(providers: [ReprocessingTestProvider(
            providerID: "saved-provider",
            modelID: "saved-model",
            availability: .available,
            result: "unexpected",
            failure: nil,
            recorder: recorder)])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())

        let result = await useCase.process(
            text: "Rohtext",
            input: makeInput(
                locale: Locale(identifier: "en_US"),
                snippetRules: [],
                dictionaryTerms: [],
                selectedProviderID: "saved-provider",
                selectedModelID: nil),
            aiService: service)

        XCTAssertEqual(
            result.aiUnavailableReason,
            "The saved AI selection is unavailable because this attempt has no selected model. Keeping the original text.")
        XCTAssertEqual(result.transcript, "Rohtext")
        XCTAssertEqual(
            result.outcome,
            .bypassed(text: "Rohtext", reason: "AI processing skipped because no usable model is selected."))
        let request = await recorder.request()
        XCTAssertNil(request)
    }

    func testMissingSavedProviderIdentitySkipsProviderAndReturnsExactReason() async {
        let recorder = ReprocessingRequestRecorder()
        let service = AIProcessingService(providers: [ReprocessingTestProvider(
            providerID: "saved-provider",
            modelID: "saved-model",
            availability: .available,
            result: "unexpected",
            failure: nil,
            recorder: recorder)])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())

        let result = await useCase.process(
            text: "Rohtext",
            input: makeInput(
                locale: Locale(identifier: "en_US"),
                snippetRules: [],
                dictionaryTerms: [],
                selectedProviderID: nil,
                selectedModelID: "saved-model"),
            aiService: service)

        XCTAssertEqual(
            result.aiUnavailableReason,
            "The saved AI selection is unavailable because this attempt has no provider identity. Keeping the original text.")
        XCTAssertEqual(result.transcript, "Rohtext")
        let request = await recorder.request()
        XCTAssertNil(request)
    }

    func testProviderIdentityMismatchUsesSavedIdentityAndKeepsOriginalText() async {
        let recorder = ReprocessingRequestRecorder()
        let service = AIProcessingService(providers: [ReprocessingTestProvider(
            providerID: "actual-provider",
            modelID: "saved-model",
            availability: .available,
            result: "unexpected",
            failure: nil,
            recorder: recorder)])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())

        let result = await useCase.process(
            text: "Rohtext",
            input: makeInput(
                locale: Locale(identifier: "en_US"),
                snippetRules: [],
                dictionaryTerms: [],
                selectedProviderID: "saved-provider",
                selectedModelID: "saved-model"),
            aiService: service)

        XCTAssertEqual(
            result.aiUnavailableReason,
            "The saved AI model saved-model belongs to provider actual-provider, but this attempt selected provider saved-provider. Keeping the original text.")
        XCTAssertEqual(result.transcript, "Rohtext")
        let request = await recorder.request()
        XCTAssertNil(request)
    }

    func testSavedModelIDMustExactlyMatchCatalogModelID() async {
        let recorder = ReprocessingRequestRecorder()
        let service = AIProcessingService(providers: [ReprocessingTestProvider(
            providerID: "saved-provider",
            modelID: "saved-model-v2",
            availability: .available,
            result: "unexpected",
            failure: nil,
            recorder: recorder)])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())

        let result = await useCase.process(
            text: "Rohtext",
            input: makeInput(
                locale: Locale(identifier: "en_US"),
                snippetRules: [],
                dictionaryTerms: [],
                selectedProviderID: "saved-provider",
                selectedModelID: "saved-model"),
            aiService: service)

        XCTAssertEqual(
            result.aiUnavailableReason,
            "The saved AI model saved-model is not available in the configured provider catalog. Keeping the original text.")
        XCTAssertEqual(result.transcript, "Rohtext")
        let request = await recorder.request()
        XCTAssertNil(request)
    }

    func testUnavailableSavedModelDoesNotInvokeAI() async {
        let recorder = ReprocessingRequestRecorder()
        let service = AIProcessingService(providers: [ReprocessingTestProvider(
            providerID: "saved-provider",
            modelID: "saved-model",
            availability: .unavailable(reason: "provider disabled"),
            result: "unexpected",
            failure: nil,
            recorder: recorder)])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())

        let result = await useCase.process(
            text: "Rohtext",
            input: makeInput(
                locale: Locale(identifier: "en_US"),
                snippetRules: [],
                dictionaryTerms: [],
                selectedProviderID: "saved-provider",
                selectedModelID: "saved-model"),
            aiService: service)

        XCTAssertEqual(
            result.aiUnavailableReason,
            "The saved AI model saved-model is unavailable: provider disabled Keeping the original text.")
        XCTAssertEqual(result.transcript, "Rohtext")
        let request = await recorder.request()
        XCTAssertNil(request)
    }

    func testAIProviderFailurePreservesSnippetTextAndOutcome() async {
        let recorder = ReprocessingRequestRecorder()
        let provider = ReprocessingTestProvider(
            providerID: "saved-provider",
            modelID: "saved-model",
            availability: .available,
            result: "unused",
            failure: ReprocessingTestFailure.provider,
            recorder: recorder)
        let service = AIProcessingService(providers: [provider])
        let useCase = DictationReprocessingTextUseCase(finalTextProcessing: FinalTextPipeline())

        let result = await useCase.process(
            text: "hallo cortexa",
            input: makeInput(
                locale: Locale(identifier: "de_DE"),
                snippetRules: [SnippetRule(trigger: "cortexa", replacement: "Cortexa")],
                dictionaryTerms: [],
                selectedProviderID: "saved-provider",
                selectedModelID: "saved-model"),
            aiService: service)

        XCTAssertEqual(result.transcript, "hallo Cortexa")
        XCTAssertNil(result.aiUnavailableReason)
        guard case .failedFallback(let text, let modelID, let reason) = result.outcome else {
            return XCTFail("Expected the AI service to preserve its failed fallback outcome.")
        }
        XCTAssertEqual(text, "hallo Cortexa")
        XCTAssertEqual(modelID, "saved-model")
        XCTAssertTrue(reason.contains("Keeping the original text."))
    }

    private func makeInput(
        locale: Locale,
        snippetRules: [SnippetRule],
        dictionaryTerms: [String],
        selectedProviderID: String?,
        selectedModelID: String?
    ) -> DictationReprocessingTextInput {
        DictationReprocessingTextInput(
            locale: locale,
            snippetRules: snippetRules,
            dictionaryTerms: dictionaryTerms,
            aiConfiguration: AIProcessingConfiguration(
                enabled: true,
                selectedModelID: selectedModelID,
                applyToFinalResult: true,
                cleanupEnabled: true,
                cleanupIntensity: 0.6),
            selectedProviderID: selectedProviderID)
    }
}

private enum ReprocessingTestFailure: Error, Sendable {
    case provider
}

private struct ReprocessingTestProvider: AITextProcessingProviding {
    let providerID: String
    let modelID: String
    let availability: AIModelAvailability
    let result: String
    let failure: ReprocessingTestFailure?
    let recorder: ReprocessingRequestRecorder

    init(
        providerID: String,
        modelID: String,
        availability: AIModelAvailability,
        result: String,
        failure: ReprocessingTestFailure?,
        recorder: ReprocessingRequestRecorder
    ) {
        self.providerID = providerID
        self.modelID = modelID
        self.availability = availability
        self.result = result
        self.failure = failure
        self.recorder = recorder
    }

    var providerKind: AIProviderKind { .remoteAPI }

    func models() -> [AIModelDescriptor] {
        [AIModelDescriptor(
            id: modelID,
            providerID: providerID,
            displayName: "Test model",
            providerKind: providerKind,
            availability: availability,
            quickSettingsEligible: false)]
    }

    func process(_ request: AIProcessingRequest, model: AIModelDescriptor) async throws -> String {
        await recorder.record(request)
        if let failure { throw failure }
        return result
    }
}

private actor ReprocessingRequestRecorder {
    private var storedRequest: AIProcessingRequest?

    func record(_ request: AIProcessingRequest) {
        storedRequest = request
    }

    func request() -> AIProcessingRequest? {
        storedRequest
    }
}
