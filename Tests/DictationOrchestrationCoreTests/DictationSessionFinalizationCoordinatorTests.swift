import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import XCTest

final class DictationSessionFinalizationCoordinatorTests: XCTestCase {
    func testFinalizeRunsStagesInOrderAndReturnsProcessedResult() async throws {
        let sessionID = UUID()
        let steps = LockedFinalizationSteps()
        let transcript = FinalizedDictationTranscript(text: "raw", languageCode: "en")
        let expectedResult = DictationFinalTextResult(
            transcript: "cleaned",
            languageCode: "en",
            processingOutcome: .bypassed(text: "cleaned", reason: "Test"))
        let request = makeRequest()
        let coordinator = DictationSessionFinalizationCoordinator(
            operations: DictationSessionFinalizationOperations(
                drainAudioCapture: { steps.append("drain") },
                finalizeAudio: { receivedSessionID in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    steps.append("finalize-audio")
                    return transcript
                },
                waitForLiveInsertion: { steps.append("wait-live-insertion") },
                ensureSessionActive: { receivedSessionID in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    steps.append("ensure-active")
                },
                makeFinalTextRequest: { receivedSessionID in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    steps.append("make-request")
                    return request
                },
                processFinalText: { receivedSessionID, receivedTranscript, receivedRequest in
                    XCTAssertEqual(receivedSessionID, sessionID)
                    XCTAssertEqual(receivedTranscript, transcript)
                    XCTAssertEqual(receivedRequest.fallbackLocale.identifier, request.fallbackLocale.identifier)
                    XCTAssertEqual(receivedRequest.aiDisabledReason, request.aiDisabledReason)
                    steps.append("process-text")
                    return expectedResult
                }))

        let result = try await coordinator.finalize(sessionID: sessionID)

        XCTAssertEqual(steps.snapshot(), [
            "drain", "finalize-audio", "wait-live-insertion", "ensure-active", "make-request", "process-text"
        ])
        XCTAssertEqual(result.transcript, "cleaned")
        XCTAssertEqual(result.languageCode, "en")
    }

    func testFinalizeStopsImmediatelyWhenAudioFinalizationIsCancelled() async {
        let steps = LockedFinalizationSteps()
        let request = makeRequest()
        let coordinator = DictationSessionFinalizationCoordinator(
            operations: DictationSessionFinalizationOperations(
                drainAudioCapture: { steps.append("drain") },
                finalizeAudio: { _ in
                    steps.append("finalize-audio")
                    throw CancellationError()
                },
                waitForLiveInsertion: { steps.append("wait-live-insertion") },
                ensureSessionActive: { _ in steps.append("ensure-active") },
                makeFinalTextRequest: { _ in
                    steps.append("make-request")
                    return request
                },
                processFinalText: { _, _, _ in
                    steps.append("process-text")
                    return DictationFinalTextResult(
                        transcript: "unexpected",
                        languageCode: "en",
                        processingOutcome: .bypassed(text: "unexpected", reason: "Unexpected"))
                }))

        do {
            _ = try await coordinator.finalize(sessionID: UUID())
            XCTFail("Cancellation from audio finalization must stop the remaining stages.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(steps.snapshot(), ["drain", "finalize-audio"])
    }

    func testFinalizeStopsWhenAudioDrainFails() async {
        let steps = LockedFinalizationSteps()
        let request = makeRequest()
        let coordinator = DictationSessionFinalizationCoordinator(
            operations: DictationSessionFinalizationOperations(
                drainAudioCapture: {
                    steps.append("drain")
                    throw FinalizationFailure.audioDrain
                },
                finalizeAudio: { _ in
                    steps.append("finalize-audio")
                    return FinalizedDictationTranscript(text: "unexpected", languageCode: "en")
                },
                waitForLiveInsertion: { steps.append("wait-live-insertion") },
                ensureSessionActive: { _ in steps.append("ensure-active") },
                makeFinalTextRequest: { _ in
                    steps.append("make-request")
                    return request
                },
                processFinalText: { _, _, _ in
                    steps.append("process-text")
                    return DictationFinalTextResult(
                        transcript: "unexpected",
                        languageCode: "en",
                        processingOutcome: .bypassed(text: "unexpected", reason: "Unexpected"))
                }))

        do {
            _ = try await coordinator.finalize(sessionID: UUID())
            XCTFail("A failed audio drain must stop finalization.")
        } catch FinalizationFailure.audioDrain {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(steps.snapshot(), ["drain"])
    }

    func testSessionInvalidationAfterLiveInsertionSkipsRequestAndTextProcessing() async {
        let steps = LockedFinalizationSteps()
        let request = makeRequest()
        let coordinator = DictationSessionFinalizationCoordinator(
            operations: DictationSessionFinalizationOperations(
                drainAudioCapture: { steps.append("drain") },
                finalizeAudio: { _ in
                    steps.append("finalize-audio")
                    return FinalizedDictationTranscript(text: "raw", languageCode: "en")
                },
                waitForLiveInsertion: { steps.append("wait-live-insertion") },
                ensureSessionActive: { _ in
                    steps.append("ensure-active")
                    throw CancellationError()
                },
                makeFinalTextRequest: { _ in
                    steps.append("make-request")
                    return request
                },
                processFinalText: { _, _, _ in
                    steps.append("process-text")
                    return DictationFinalTextResult(
                        transcript: "unexpected",
                        languageCode: "en",
                        processingOutcome: .bypassed(text: "unexpected", reason: "Unexpected"))
                }))

        do {
            _ = try await coordinator.finalize(sessionID: UUID())
            XCTFail("A stale session must not create or process a final-text request.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(steps.snapshot(), [
            "drain", "finalize-audio", "wait-live-insertion", "ensure-active",
        ])
    }

    private func makeRequest() -> DictationFinalTextRequest {
        DictationFinalTextRequest(
            fallbackLocale: Locale(identifier: "en_US"),
            snippetMatcher: nil,
            aiService: AIProcessingService(providers: []),
            configuration: AIProcessingConfiguration(
                enabled: false,
                selectedModelID: nil,
                applyToFinalResult: false),
            context: nil,
            dictionaryTerms: [],
            aiDisabledReason: "Test")
    }
}

private enum FinalizationFailure: Error {
    case audioDrain
}

private final class LockedFinalizationSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
