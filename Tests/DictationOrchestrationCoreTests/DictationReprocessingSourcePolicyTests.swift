import DictationOrchestrationCore
import XCTest

final class DictationReprocessingSourcePolicyTests: XCTestCase {
    private let policy = DictationReprocessingSourcePolicy()

    func testSavedASRCheckpointTakesPriorityOverAudioAndActiveResult() throws {
        let source = try policy.select(
            savedASRTranscript: "checkpoint",
            hasConfirmedAudio: true,
            hasCompatibleASRConfiguration: true,
            activeResultTranscript: "older result",
            pipelineVersion: 1)

        XCTAssertEqual(source, .savedASRCheckpoint(transcript: "checkpoint"))
    }

    func testConfirmedAudioTakesPriorityOverActiveResult() throws {
        let source = try policy.select(
            savedASRTranscript: nil,
            hasConfirmedAudio: true,
            hasCompatibleASRConfiguration: true,
            activeResultTranscript: "older result",
            pipelineVersion: 1)

        XCTAssertEqual(source, .confirmedAudio)
    }

    func testActiveResultIsUsedWhenAudioCannotBeReprocessed() throws {
        let source = try policy.select(
            savedASRTranscript: nil,
            hasConfirmedAudio: false,
            hasCompatibleASRConfiguration: true,
            activeResultTranscript: "saved result",
            pipelineVersion: 1)

        XCTAssertEqual(source, .activeResult(transcript: "saved result"))
    }

    func testEmptyCheckpointAndEmptyResultDoNotBecomeRecoverySources() throws {
        let source = try policy.select(
            savedASRTranscript: "",
            hasConfirmedAudio: false,
            hasCompatibleASRConfiguration: true,
            activeResultTranscript: "",
            pipelineVersion: 1)

        XCTAssertEqual(source, .activeResult(transcript: ""))
    }

    func testConfirmedAudioWithoutASRConfigurationHasSpecificFailure() {
        XCTAssertThrowsError(try policy.select(
            savedASRTranscript: nil,
            hasConfirmedAudio: true,
            hasCompatibleASRConfiguration: false,
            activeResultTranscript: nil,
            pipelineVersion: 0)) { error in
            XCTAssertEqual(
                error as? DictationReprocessingSourceSelectionError,
                .confirmedAudioHasNoCompatibleASRConfiguration)
        }
    }

    func testMissingSourcesHaveSpecificFailure() {
        XCTAssertThrowsError(try policy.select(
            savedASRTranscript: nil,
            hasConfirmedAudio: false,
            hasCompatibleASRConfiguration: false,
            activeResultTranscript: nil,
            pipelineVersion: 1)) { error in
            XCTAssertEqual(error as? DictationReprocessingSourceSelectionError, .noRecoverableSource)
        }
    }
}
