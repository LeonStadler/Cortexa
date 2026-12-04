import AIProcessingCore
import DictationOrchestrationCore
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
            input: LiveTextProcessingInput(
                locale: Locale(identifier: "de-DE"),
                aiService: service,
                configuration: configuration,
                context: "  Thema für das Meeting  ",
                dictionaryTerms: [" Cortexa ", "", " NeMo "]))

        let request = await recorder.capturedRequest()
        XCTAssertEqual(outcome, .processed(text: "Aktueller Live-Entwurf", modelID: "live-pipeline-model"))
        XCTAssertEqual(request?.text, "Aktueller Live-Entwurf")
        XCTAssertEqual(request?.stage, .live)
        XCTAssertEqual(request?.localeIdentifier, "de-DE")
        XCTAssertEqual(request?.configuration, configuration)
        XCTAssertEqual(request?.context, "Thema für das Meeting")
        XCTAssertEqual(request?.dictionaryTerms, ["Cortexa", "NeMo"])
    }

    func testLiveUseCaseProcessesCurrentSnapshotAndPreservesSequence() async {
        let recorder = LiveRequestRecorder()
        let service = AIProcessingService(providers: [LivePipelineTestProvider(recorder: recorder)])
        let timestamp = Date(timeIntervalSince1970: 1_000)
        var reportedOutcome: AIProcessingOutcome?
        let useCase = makeUseCase(
            resilienceCoordinator: LiveAIResilienceCoordinator(),
            now: { timestamp },
            isGenerationCurrent: { $0 == 4 },
            inputProvider: { _ in self.makeInput(service: service) },
            onMissingInput: {},
            onOutcome: { reportedOutcome = $0 })

        let result = await useCase.process(
            LiveInsertionRequest(generation: 4, sequence: 12, text: "Live-Text"))

        XCTAssertEqual(result, LiveTextProcessingResult(generation: 4, sequence: 12, text: "Live-Text"))
        XCTAssertEqual(reportedOutcome, .processed(text: "Live-Text", modelID: "live-pipeline-model"))
        let request = await recorder.capturedRequest()
        XCTAssertEqual(request?.stage, .live)
        XCTAssertEqual(request?.context, "Sitzungskontext")
    }

    func testLiveUseCaseReturnsRawTextForStaleGenerationWithoutReadingSnapshot() async {
        var snapshotLoads = 0
        var missingInputDiagnostics = 0
        let useCase = makeUseCase(
            resilienceCoordinator: LiveAIResilienceCoordinator(),
            now: { Date(timeIntervalSince1970: 1_000) },
            isGenerationCurrent: { _ in false },
            inputProvider: { _ in
                snapshotLoads += 1
                return nil
            },
            onMissingInput: { missingInputDiagnostics += 1 },
            onOutcome: { _ in })

        let result = await useCase.process(
            LiveInsertionRequest(generation: 3, sequence: 8, text: "Rohtext"))

        XCTAssertEqual(result, LiveTextProcessingResult(generation: 3, sequence: 8, text: "Rohtext"))
        XCTAssertEqual(snapshotLoads, 0)
        XCTAssertEqual(missingInputDiagnostics, 0)
    }

    func testLiveUseCaseReturnsRawTextAndDiagnosesMissingSessionService() async {
        var missingInputDiagnostics = 0
        let useCase = makeUseCase(
            resilienceCoordinator: LiveAIResilienceCoordinator(),
            now: { Date(timeIntervalSince1970: 1_000) },
            isGenerationCurrent: { _ in true },
            inputProvider: { _ in nil },
            onMissingInput: { missingInputDiagnostics += 1 },
            onOutcome: { _ in })

        let result = await useCase.process(
            LiveInsertionRequest(generation: 3, sequence: 8, text: "Rohtext"))

        XCTAssertEqual(result.text, "Rohtext")
        XCTAssertEqual(missingInputDiagnostics, 1)
    }

    func testLiveUseCaseKeepsRawTextWhileTransientFailureCooldownIsActive() async {
        let timestamp = Date(timeIntervalSince1970: 1_000)
        let resilienceCoordinator = LiveAIResilienceCoordinator()
        resilienceCoordinator.recordLiveOutcome(
            .failedFallback(text: "Rohtext", modelID: "remote-model", reason: "network timeout"),
            at: timestamp)
        var snapshotLoads = 0
        let useCase = makeUseCase(
            resilienceCoordinator: resilienceCoordinator,
            now: { timestamp.addingTimeInterval(1) },
            isGenerationCurrent: { _ in true },
            inputProvider: { _ in
                snapshotLoads += 1
                return nil
            },
            onMissingInput: {},
            onOutcome: { _ in })

        let result = await useCase.process(
            LiveInsertionRequest(generation: 3, sequence: 8, text: "Rohtext"))

        XCTAssertEqual(result.text, "Rohtext")
        XCTAssertEqual(snapshotLoads, 0)
    }

    func testLiveUseCaseDropsProcessedTextIfGenerationChangesDuringAI() async {
        let recorder = LiveRequestRecorder()
        let service = AIProcessingService(providers: [LivePipelineTestProvider(recorder: recorder)])
        var generationChecks = 0
        let useCase = makeUseCase(
            resilienceCoordinator: LiveAIResilienceCoordinator(),
            now: { Date(timeIntervalSince1970: 1_000) },
            isGenerationCurrent: { _ in
                generationChecks += 1
                return generationChecks == 1
            },
            inputProvider: { _ in self.makeInput(service: service) },
            onMissingInput: {},
            onOutcome: { _ in })

        let result = await useCase.process(
            LiveInsertionRequest(generation: 3, sequence: 8, text: "Veralteter AI-Text"))
        let capturedRequest = await recorder.capturedRequest()

        XCTAssertEqual(result.text, "Veralteter AI-Text")
        XCTAssertEqual(generationChecks, 2)
        XCTAssertNotNil(capturedRequest)
    }

    private func makeUseCase(
        resilienceCoordinator: LiveAIResilienceCoordinator,
        now: @escaping () -> Date,
        isGenerationCurrent: @escaping (UInt64) -> Bool,
        inputProvider: @escaping (UInt64) -> LiveTextProcessingInput?,
        onMissingInput: @escaping () -> Void,
        onOutcome: @escaping (AIProcessingOutcome) -> Void
    ) -> DictationLiveTextUseCase {
        DictationLiveTextUseCase(
            pipeline: LiveTextPipeline(),
            resilienceCoordinator: resilienceCoordinator,
            now: now,
            isGenerationCurrent: isGenerationCurrent,
            inputProvider: inputProvider,
            onMissingInput: onMissingInput,
            onOutcome: onOutcome)
    }

    private func makeInput(service: AIProcessingService) -> LiveTextProcessingInput {
        LiveTextProcessingInput(
            locale: Locale(identifier: "de-DE"),
            aiService: service,
            configuration: AIProcessingConfiguration(
                enabled: true,
                selectedModelID: "live-pipeline-model",
                applyDuringLiveInsertion: true),
            context: "Sitzungskontext",
            dictionaryTerms: ["Cortexa"])
    }
}
