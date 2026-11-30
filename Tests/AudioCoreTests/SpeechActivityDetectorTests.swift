import Foundation
import AudioCore
import XCTest

final class SpeechActivityDetectorTests: XCTestCase {
    func testActivityActivatesAfterTwoLoudChunks() {
        var detector = SpeechActivityDetector()

        detector.observe(samples: [0.01])
        XCTAssertFalse(detector.snapshot().isSpeechDetected)

        detector.observe(samples: [0.01])
        XCTAssertTrue(detector.snapshot().isSpeechDetected)
    }

    func testMiddleBandPreservesActivationStreak() {
        var detector = SpeechActivityDetector()

        detector.observe(samples: [0.01])
        detector.observe(samples: [0.006])
        XCTAssertFalse(detector.snapshot().isSpeechDetected)

        detector.observe(samples: [0.01])
        XCTAssertTrue(detector.snapshot().isSpeechDetected)
    }

    func testReleaseChunkDecrementsActivationStreak() {
        var detector = SpeechActivityDetector()

        detector.observe(samples: [0.01])
        detector.observe(samples: [0])
        detector.observe(samples: [0.01])
        XCTAssertFalse(detector.snapshot().isSpeechDetected)

        detector.observe(samples: [0.01])
        XCTAssertTrue(detector.snapshot().isSpeechDetected)
    }

    func testPeakCanAdvanceStreakWhenRMSIsBelowItsActivationThreshold() {
        var detector = SpeechActivityDetector()
        var peakChunk = [Float](repeating: 0, count: 64)
        peakChunk[0] = 0.03

        detector.observe(samples: peakChunk)
        XCTAssertLessThan(
            detector.snapshot().maximumRMS,
            SpeechActivityDetector.rmsActivationThreshold)
        XCTAssertEqual(detector.snapshot().maximumPeak, 0.03)
        XCTAssertFalse(detector.snapshot().isSpeechDetected)

        detector.observe(samples: peakChunk)
        XCTAssertTrue(detector.snapshot().isSpeechDetected)
    }

    func testMaximumLevelsAccumulateUntilReset() {
        var detector = SpeechActivityDetector()
        detector.observe(samples: [0.02, -0.02])
        detector.observe(samples: [0.02, -0.02])
        detector.observe(samples: [0.001, -0.001])

        let accumulated = detector.snapshot()
        XCTAssertEqual(accumulated.maximumRMS, 0.02, accuracy: 0.000_001)
        XCTAssertEqual(accumulated.maximumPeak, 0.02)
        XCTAssertTrue(accumulated.isSpeechDetected)

        detector.reset()

        let reset = detector.snapshot()
        XCTAssertFalse(reset.isSpeechDetected)
        XCTAssertEqual(reset.maximumRMS, 0)
        XCTAssertEqual(reset.maximumPeak, 0)
    }
}
