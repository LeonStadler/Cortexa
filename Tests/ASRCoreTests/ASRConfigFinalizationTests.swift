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
        XCTAssertEqual(configuration.threadCount, 4)
        let currentJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        XCTAssertNil(currentJSON["backend"])
    }

    func testFinalizationPromotesStreamingQualityWithoutChangingModelInputs() {
        let streaming = ASRConfig(
            languageHint: "de-AT",
            initialPrompt: "Cortexa",
            translationMode: .toEnglish,
            modelID: "whisper-large-v3-turbo",
            maximumRecordingDurationSeconds: 1_800,
            latencyProfile: .streaming,
            threadCount: 6,
            beamSize: 1,
            chunkMilliseconds: 280)

        let final = streaming.finalizationConfiguration()

        XCTAssertEqual(final.languageHint, streaming.languageHint)
        XCTAssertEqual(final.initialPrompt, streaming.initialPrompt)
        XCTAssertEqual(final.translationMode, streaming.translationMode)
        XCTAssertEqual(final.modelID, streaming.modelID)
        XCTAssertEqual(final.maximumRecordingDurationSeconds, streaming.maximumRecordingDurationSeconds)
        XCTAssertEqual(final.latencyProfile, .quality)
        XCTAssertEqual(final.threadCount, streaming.threadCount)
        XCTAssertEqual(final.beamSize, 3)
        XCTAssertEqual(final.chunkMilliseconds, 420)
    }

    func testWhisperAdapterOwnsFinalizationQualityPromotion() {
        let streaming = ASRConfig(
            languageHint: "de",
            modelID: "whisper.standard",
            latencyProfile: .streaming,
            beamSize: 1,
            chunkMilliseconds: 280)

        let final = WhisperCppEngine().finalTranscriptionConfiguration(for: streaming)

        XCTAssertEqual(final.latencyProfile, .quality)
        XCTAssertEqual(final.beamSize, 3)
        XCTAssertEqual(final.chunkMilliseconds, 420)
    }

    func testQualityConfigurationKeepsHigherRequestedDecodeSettings() {
        let quality = ASRConfig(
            languageHint: "en",
            modelID: "model",
            latencyProfile: .quality,
            threadCount: 4,
            beamSize: 8,
            chunkMilliseconds: 900)

        let final = quality.finalizationConfiguration()

        XCTAssertEqual(final.beamSize, 8)
        XCTAssertEqual(final.chunkMilliseconds, 900)
        XCTAssertEqual(final.latencyProfile, .quality)
    }
}
