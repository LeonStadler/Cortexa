import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import SessionCore
import SnippetCore
import XCTest
@testable import AppShellSupport

final class DictationFinalTextUseCaseTests: XCTestCase {
    func testFinalTextUseCaseProcessesAndTransitionsSessionToInsertion() async throws {
        let sessionID = UUID()
        let sessionState = makeFinalizingSession(sessionID: sessionID)
        let useCase = DictationFinalTextUseCase(
            session: DictationFinalizationSessionAdapter(sessionState: sessionState),
            textPipeline: FinalTextPipeline())
        let request = DictationFinalTextRequest(
            fallbackLocale: Locale(identifier: "fr_FR"),
            snippetMatcher: DefaultSnippetMatcher(rules: [
                SnippetRule(trigger: "cortexa", replacement: "Cortexa")
            ]),
            aiService: AIProcessingService(providers: []),
            configuration: AIProcessingConfiguration(
                enabled: true,
                selectedModelID: nil,
                applyToFinalResult: false),
            context: nil,
            dictionaryTerms: [],
            aiDisabledReason: "Final AI is disabled for this attempt.")

        let result = try await useCase.process(
            sessionID: sessionID,
            transcript: "Bonjour cortexa (music)",
            languageCode: "de",
            request: request)

        XCTAssertEqual(result.transcript, "Bonjour Cortexa")
        XCTAssertEqual(result.languageCode, "de")
        XCTAssertEqual(sessionState.snapshot().state, .inserting)
    }

    func testSessionFailureDuringTextProcessingPreventsFinalSegmentTransition() async {
        let sessionID = UUID()
        let sessionState = makeFinalizingSession(sessionID: sessionID)
        let textPipeline = SessionFailingTextPipeline(sessionState: sessionState, sessionID: sessionID)
        let useCase = DictationFinalTextUseCase(
            session: DictationFinalizationSessionAdapter(sessionState: sessionState),
            textPipeline: textPipeline)

        do {
            _ = try await useCase.process(
                sessionID: sessionID,
                transcript: "late result",
                languageCode: "en",
                request: makeRequest())
            XCTFail("Finalization must stop after the session enters an error state.")
        } catch DictationFinalTextUseCaseError.sessionFinalizationInterrupted {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(
            sessionState.snapshot().state,
            .error(recoverable: true, message: "Injected text processing failure"))
    }

    func testExplicitCancelRemainsCancellationDuringFinalization() async {
        let sessionID = UUID()
        let sessionState = makeFinalizingSession(sessionID: sessionID)
        _ = sessionState.handle(.cancelRequested(sessionID: sessionID), forSessionID: sessionID)
        let useCase = DictationFinalTextUseCase(
            session: DictationFinalizationSessionAdapter(sessionState: sessionState),
            textPipeline: FinalTextPipeline())

        do {
            _ = try await useCase.process(
                sessionID: sessionID,
                transcript: "cancelled",
                languageCode: "en",
                request: makeRequest())
            XCTFail("Cancelled finalization must not continue.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(sessionState.snapshot().state, .cancelled)
    }

    private func makeFinalizingSession(sessionID: UUID) -> DictationSessionOwner {
        let state = DictationSessionOwner()
        _ = state.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        _ = state.handle(.recordingStarted(sessionID: sessionID))
        _ = state.handle(.stopRequested(sessionID: sessionID))
        return state
    }

    private func makeRequest() -> DictationFinalTextRequest {
        DictationFinalTextRequest(
            fallbackLocale: Locale(identifier: "de_DE"),
            snippetMatcher: nil,
            aiService: AIProcessingService(providers: []),
            configuration: AIProcessingConfiguration(
                enabled: false,
                selectedModelID: nil,
                applyToFinalResult: false),
            context: nil,
            dictionaryTerms: [],
            aiDisabledReason: "Final AI is disabled.")
    }
}

private final class SessionFailingTextPipeline: FinalTextProcessing {
    private let sessionState: DictationSessionOwner
    private let sessionID: UUID

    init(sessionState: DictationSessionOwner, sessionID: UUID) {
        self.sessionState = sessionState
        self.sessionID = sessionID
    }

    func process(text: String, input: FinalTextPipelineInput) async -> FinalTextPipelineResult {
        _ = sessionState.handle(
            .sessionFailed(sessionID: sessionID, reason: "Injected text processing failure"),
            forSessionID: sessionID)
        return FinalTextPipelineResult(
            transcript: text,
            outcome: .bypassed(text: text, reason: "Test"))
    }
}
