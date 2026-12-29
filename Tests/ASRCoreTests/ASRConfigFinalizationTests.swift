import ASRCore
import XCTest

final class ASRConfigFinalizationTests: XCTestCase {
    func testLegacySerializedBackendIsIgnoredWhenDecodingNeutralConfiguration() throws {
        let legacyJSON = Data(
            """
            {
              "languageHint": "de",
              "initialPrompt": null,
              "translationMode": "original",
              "modelID": "whisper.standard",
              "backend": "whisperCpp",
              "maximumRecordingDurationSeconds": null,
              "latencyProfile": "quality",
              "threadCount": 4,
              "beamSize": 5,
              "chunkMilliseconds": 600
            }
            """.utf8)

        let configuration = try JSONDecoder().decode(ASRConfig.self, from: legacyJSON)

        XCTAssertEqual(configuration.modelID, "whisper.standard")
        XCTAssertEqual(configuration.latencyProfile, .quality)
        XCTAssertEqual(configuration.whisperDecodingOptions?.threadCount, 4)
        XCTAssertEqual(configuration.whisperDecodingOptions?.beamSize, 5)
        XCTAssertEqual(configuration.whisperDecodingOptions?.chunkMilliseconds, 600)
        let currentJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        XCTAssertNil(currentJSON["backend"])
        XCTAssertNil(currentJSON["threadCount"])
        XCTAssertNotNil(currentJSON["whisperDecodingOptions"])
    }

    func testPartiallySerializedLegacyWhisperOptionsAreRejected() {
        let incompleteLegacyJSON = Data(
            """
            {
              "languageHint": "de",
              "initialPrompt": null,
              "translationMode": "original",
              "modelID": "whisper.standard",
              "maximumRecordingDurationSeconds": null,
              "latencyProfile": "quality",
              "threadCount": 4,
              "beamSize": 5
            }
            """.utf8)

        XCTAssertThrowsError(try JSONDecoder().decode(ASRConfig.self, from: incompleteLegacyJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected a corrupted-data error for a partial legacy configuration, got \(error).")
            }
        }
    }

    func testWhisperFinalizationPromotesQualityWithoutChangingModelInputs() {
        let streaming = ASRConfig(
            languageHint: "de-AT",
            initialPrompt: "Cortexa",
            translationMode: .toEnglish,
            modelID: "whisper-large-v3-turbo",
            maximumRecordingDurationSeconds: 1_800,
            latencyProfile: .streaming,
            whisperDecodingOptions: WhisperDecodingOptions(
                threadCount: 6,
                beamSize: 1,
                chunkMilliseconds: 280))

        let final = WhisperCppEngine().finalTranscriptionConfiguration(for: streaming)

        XCTAssertEqual(final.languageHint, streaming.languageHint)
        XCTAssertEqual(final.initialPrompt, streaming.initialPrompt)
        XCTAssertEqual(final.translationMode, streaming.translationMode)
        XCTAssertEqual(final.modelID, streaming.modelID)
        XCTAssertEqual(final.maximumRecordingDurationSeconds, streaming.maximumRecordingDurationSeconds)
        XCTAssertEqual(final.latencyProfile, .quality)
        XCTAssertEqual(final.whisperDecodingOptions?.threadCount, 6)
        XCTAssertEqual(final.whisperDecodingOptions?.beamSize, 3)
        XCTAssertEqual(final.whisperDecodingOptions?.chunkMilliseconds, 420)
    }

    func testWhisperAdapterOwnsFinalizationQualityPromotion() {
        let streaming = ASRConfig(
            languageHint: "de",
            modelID: "whisper.standard",
            latencyProfile: .streaming,
            whisperDecodingOptions: WhisperDecodingOptions(
                threadCount: 0,
                beamSize: 1,
                chunkMilliseconds: 280))

        let final = WhisperCppEngine().finalTranscriptionConfiguration(for: streaming)

        XCTAssertEqual(final.latencyProfile, .quality)
        XCTAssertEqual(final.whisperDecodingOptions?.beamSize, 3)
        XCTAssertEqual(final.whisperDecodingOptions?.chunkMilliseconds, 420)
    }

    func testQualityConfigurationKeepsHigherRequestedDecodeSettings() {
        let quality = ASRConfig(
            languageHint: "en",
            modelID: "model",
            latencyProfile: .quality,
            whisperDecodingOptions: WhisperDecodingOptions(
                threadCount: 4,
                beamSize: 8,
                chunkMilliseconds: 900))

        let final = WhisperCppEngine().finalTranscriptionConfiguration(for: quality)

        XCTAssertEqual(final.whisperDecodingOptions?.beamSize, 8)
        XCTAssertEqual(final.whisperDecodingOptions?.chunkMilliseconds, 900)
        XCTAssertEqual(final.latencyProfile, .quality)
    }
}
