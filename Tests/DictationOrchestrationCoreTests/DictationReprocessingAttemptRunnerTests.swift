import AIProcessingCore
import ASRCore
import DictationOrchestrationCore
import Foundation
import XCTest

final class DictationReprocessingAttemptRunnerTests: XCTestCase {
    func testSavedASRCheckpointIsNormalizedConfirmedThenSentToTextStage() async throws {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(text: "recognized", segments: [], language: nil),
            textResult: nil,
            cancelAfterTranscription: false,
            cancelAfterCheckpoint: false,
            cancelDuringText: false)
        let result = try await makeRunner(trace: trace).run(
            source: .savedASRCheckpoint(
                text: "  gespeicherter\n Text  ",
                recognizedLanguageCode: "de"))

        let events = await trace.events()
        XCTAssertEqual(
            events,
            ["save:  gespeicherter\n Text  :de", "text:gespeicherter Text"])
        XCTAssertEqual(result.transcript, "Final: gespeicherter Text")
        XCTAssertEqual(result.languageCode, "de")
        XCTAssertEqual(result.outcome, .processed(text: "Final: gespeicherter Text", modelID: "test-model"))
        XCTAssertEqual(result.aiUnavailableReason, "No provider available")
    }

    func testConfirmedAudioIsTranscribedAndCheckpointedBeforeTextStage() async throws {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(
                text: "  erkannter\n Text  ",
                segments: [],
                language: nil),
            textResult: makeTextResult(transcript: "Final: erkannter Text"),
            cancelAfterTranscription: false,
            cancelAfterCheckpoint: false,
            cancelDuringText: false)
        let audioURL = URL(fileURLWithPath: "/tmp/reprocessing-confirmed.wav")

        let result = try await makeRunner(trace: trace).run(
            source: .confirmedAudio(url: audioURL, fallbackLanguageCode: "en"))

        let events = await trace.events()
        XCTAssertEqual(
            events,
            ["transcribe:\(audioURL.path)", "save:  erkannter\n Text  :en", "text:erkannter Text"])
        XCTAssertEqual(result.transcript, "Final: erkannter Text")
        XCTAssertEqual(result.languageCode, "en")
    }

    func testConfirmedAudioPrefersRecognizedLanguageOverFallback() async throws {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(text: "speech", segments: [], language: "fr"),
            textResult: makeTextResult(transcript: "speech"),
            cancelAfterTranscription: false,
            cancelAfterCheckpoint: false,
            cancelDuringText: false)

        let result = try await makeRunner(trace: trace).run(
            source: .confirmedAudio(
                url: URL(fileURLWithPath: "/tmp/reprocessing-confirmed.wav"),
                fallbackLanguageCode: "en"))

        XCTAssertEqual(result.languageCode, "fr")
        let events = await trace.events()
        XCTAssertEqual(events, [
            "transcribe:/tmp/reprocessing-confirmed.wav",
            "save:speech:fr",
            "text:speech",
        ])
    }

    func testActiveResultSkipsASRAndCheckpointSaving() async throws {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(text: "recognized", segments: [], language: nil),
            textResult: nil,
            cancelAfterTranscription: false,
            cancelAfterCheckpoint: false,
            cancelDuringText: false)

        let result = try await makeRunner(trace: trace).run(
            source: .activeResult(text: "  aktive\n Version ", languageCode: "de"))

        let events = await trace.events()
        XCTAssertEqual(events, ["text:aktive Version"])
        XCTAssertEqual(result.transcript, "Final: aktive Version")
        XCTAssertEqual(result.languageCode, "de")
    }

    func testCancellationAfterAudioTranscriptionStillPersistsCheckpointBeforeSkippingText() async {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(text: "recognized", segments: [], language: "de"),
            textResult: nil,
            cancelAfterTranscription: true,
            cancelAfterCheckpoint: false,
            cancelDuringText: false)
        let runner = makeRunner(trace: trace)

        do {
            _ = try await runner.run(
                source: .confirmedAudio(
                    url: URL(fileURLWithPath: "/tmp/reprocessing-confirmed.wav"),
                    fallbackLanguageCode: "en"))
            XCTFail("Expected cancellation after transcription.")
        } catch is CancellationError {
            let events = await trace.events()
            XCTAssertEqual(events, [
                "transcribe:/tmp/reprocessing-confirmed.wav",
                "save:recognized:de",
            ])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellationAfterCheckpointDoesNotRunTextStage() async {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(text: "recognized", segments: [], language: nil),
            textResult: nil,
            cancelAfterTranscription: false,
            cancelAfterCheckpoint: true,
            cancelDuringText: false)
        let runner = makeRunner(trace: trace)

        do {
            _ = try await runner.run(
                source: .savedASRCheckpoint(text: "checkpoint", recognizedLanguageCode: nil))
            XCTFail("Expected cancellation after checkpoint confirmation.")
        } catch is CancellationError {
            let events = await trace.events()
            XCTAssertEqual(events, ["save:checkpoint:nil"])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellationFromTextStageIsPropagatedAfterTextStep() async {
        let trace = ReprocessingAttemptTrace(
            recognition: FinalTranscript(text: "recognized", segments: [], language: nil),
            textResult: nil,
            cancelAfterTranscription: false,
            cancelAfterCheckpoint: false,
            cancelDuringText: true)
        let runner = makeRunner(trace: trace)

        do {
            _ = try await runner.run(source: .activeResult(text: "active", languageCode: "en"))
            XCTFail("Expected cancellation after text processing.")
        } catch is CancellationError {
            let events = await trace.events()
            XCTAssertEqual(events, ["text:active"])
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func makeRunner(trace: ReprocessingAttemptTrace) -> DictationReprocessingAttemptRunner {
        DictationReprocessingAttemptRunner(
            audioTranscriber: trace,
            checkpointStore: trace,
            textStage: trace)
    }

    private func makeTextResult(transcript: String) -> DictationReprocessingTextResult {
        DictationReprocessingTextResult(
            transcript: transcript,
            outcome: .processed(text: transcript, modelID: "test-model"),
            aiUnavailableReason: "No provider available")
    }
}

private actor ReprocessingAttemptTrace: DictationReprocessingAudioTranscribing,
    DictationReprocessingASRCheckpointSaving,
    DictationReprocessingTextProcessing
{
    private let recognition: FinalTranscript
    private let textResult: DictationReprocessingTextResult
    private let cancelAfterTranscription: Bool
    private let cancelAfterCheckpoint: Bool
    private let cancelDuringText: Bool
    private var storedEvents: [String] = []

    init(
        recognition: FinalTranscript,
        textResult: DictationReprocessingTextResult?,
        cancelAfterTranscription: Bool,
        cancelAfterCheckpoint: Bool,
        cancelDuringText: Bool
    ) {
        self.recognition = recognition
        self.textResult = textResult ?? DictationReprocessingTextResult(
            transcript: "Final: recognized",
            outcome: .processed(text: "Final: recognized", modelID: "test-model"),
            aiUnavailableReason: "No provider available")
        self.cancelAfterTranscription = cancelAfterTranscription
        self.cancelAfterCheckpoint = cancelAfterCheckpoint
        self.cancelDuringText = cancelDuringText
    }

    func transcribe(audioURL: URL) async throws -> FinalTranscript {
        storedEvents.append("transcribe:\(audioURL.path)")
        if cancelAfterTranscription { cancelCurrentTask() }
        return recognition
    }

    func saveASRCheckpoint(
        transcript: String,
        recognizedLanguageCode: String?
    ) async throws {
        storedEvents.append("save:\(transcript):\(recognizedLanguageCode ?? "nil")")
        if cancelAfterCheckpoint { cancelCurrentTask() }
    }

    func process(text: String) async throws -> DictationReprocessingTextResult {
        storedEvents.append("text:\(text)")
        if cancelDuringText { cancelCurrentTask() }
        let transcript = textResult.transcript == "Final: recognized"
            ? "Final: \(text)"
            : textResult.transcript
        let outcome = textResult.transcript == "Final: recognized"
            ? AIProcessingOutcome.processed(text: transcript, modelID: "test-model")
            : textResult.outcome
        return DictationReprocessingTextResult(
            transcript: transcript,
            outcome: outcome,
            aiUnavailableReason: textResult.aiUnavailableReason)
    }

    func events() -> [String] {
        storedEvents
    }

    private func cancelCurrentTask() {
        withUnsafeCurrentTask { task in task?.cancel() }
    }
}
