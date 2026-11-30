import AIProcessingCore
import Foundation
import XCTest
@testable import AppShellSupport

private struct CapturedLiveRequest: Sendable {
    let text: String
    let stage: AIProcessingStage
    let localeIdentifier: String
    let configuration: AIProcessingConfiguration
    let context: String?
    let dictionaryTerms: [String]
}

private actor LiveRequestRecorder {
    private var request: CapturedLiveRequest?

    func record(_ request: AIProcessingRequest) {
        self.request = CapturedLiveRequest(
            text: request.text,
            stage: request.stage,
            localeIdentifier: request.locale.identifier,
            configuration: request.configuration,
            context: request.appContextText,
            dictionaryTerms: request.dictionaryTerms)
    }

    func capturedRequest() -> CapturedLiveRequest? {
        request
    }
}

private struct LivePipelineTestProvider: AITextProcessingProviding {
    let recorder: LiveRequestRecorder

    var providerID: String { "live-pipeline-test" }
    var providerKind: AIProviderKind { .appleFoundation }

    func models() -> [AIModelDescriptor] {
        [
            AIModelDescriptor(
                id: "live-pipeline-model",
                providerID: providerID,
                requestModelID: "live-pipeline-model",
                displayName: "Live Pipeline Test",
                providerKind: providerKind,
                availability: .available,
                quickSettingsEligible: true)
        ]
    }

    func process(_ request: AIProcessingRequest, model: AIModelDescriptor) async throws -> String {
        await recorder.record(request)
        return request.text
    }
}

final class LiveTextPipelineTests: XCTestCase {
    func testLivePipelinePreservesRequestSettingsContextAndDictionary() async {
        let recorder = LiveRequestRecorder()
        let service = AIProcessingService(providers: [LivePipelineTestProvider(recorder: recorder)])
        let configuration = AIProcessingConfiguration(
            enabled: true,
            selectedModelID: "live-pipeline-model",
            applyDuringLiveInsertion: true,
            cleanupEnabled: true,
            cleanupIntensity: 0.6)

        let outcome = await LiveTextPipeline().process(
            text: "Aktueller Live-Entwurf",
            locale: Locale(identifier: "de-DE"),
            aiService: service,
            configuration: configuration,
            context: "  Thema für das Meeting  ",
            dictionaryTerms: [" Cortexa ", "", " NeMo "])

        let request = await recorder.capturedRequest()
        XCTAssertEqual(outcome, .processed(text: "Aktueller Live-Entwurf", modelID: "live-pipeline-model"))
        XCTAssertEqual(request?.text, "Aktueller Live-Entwurf")
        XCTAssertEqual(request?.stage, .live)
        XCTAssertEqual(request?.localeIdentifier, "de-DE")
        XCTAssertEqual(request?.configuration, configuration)
        XCTAssertEqual(request?.context, "Thema für das Meeting")
        XCTAssertEqual(request?.dictionaryTerms, ["Cortexa", "NeMo"])
    }
}
