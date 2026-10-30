import ASRCore
import XCTest

final class ASRConfigFinalizationTests: XCTestCase {
    func testFinalizationPromotesStreamingQualityWithoutChangingModelInputs() {
        let streaming = ASRConfig(
            languageHint: "de-AT",
            initialPrompt: "Cortexa",
            translationMode: .toEnglish,
            modelID: "whisper-large-v3-turbo",
            backend: .whisperCpp,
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
        XCTAssertEqual(final.backend, streaming.backend)
        XCTAssertEqual(final.maximumRecordingDurationSeconds, streaming.maximumRecordingDurationSeconds)
        XCTAssertEqual(final.latencyProfile, .quality)
        XCTAssertEqual(final.threadCount, streaming.threadCount)
        XCTAssertEqual(final.beamSize, 3)
        XCTAssertEqual(final.chunkMilliseconds, 420)
    }

    func testQualityConfigurationKeepsHigherRequestedDecodeSettings() {
        let quality = ASRConfig(
            languageHint: "en",
            modelID: "model",
            backend: .whisperCpp,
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
