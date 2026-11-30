import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

final class FinalTranscriptAcceptancePolicyTests: XCTestCase {
    private let policy = FinalTranscriptAcceptancePolicy()

    func testDiscardsEmptyAndPlaceholderResults() {
        let noSpeech = SpeechActivitySnapshot(isSpeechDetected: false, maximumRMS: 0, maximumPeak: 0)

        XCTAssertTrue(policy.shouldDiscard(" \n ", speechActivity: noSpeech))
        XCTAssertTrue(policy.shouldDiscard(" BLANK-AUDIO ", speechActivity: noSpeech))
        XCTAssertTrue(policy.shouldDiscard("No speech", speechActivity: noSpeech))
        XCTAssertTrue(policy.shouldDiscard("Stille", speechActivity: noSpeech))
    }

    func testDiscardsShortTextWithoutSpeechActivity() {
        let noSpeech = SpeechActivitySnapshot(isSpeechDetected: false, maximumRMS: 0, maximumPeak: 0)

        XCTAssertTrue(policy.shouldDiscard("Kurzer Satz", speechActivity: noSpeech))
    }

    func testKeepsShortTextWhenSpeechWasDetected() {
        let speech = SpeechActivitySnapshot(
            isSpeechDetected: true,
            maximumRMS: SpeechActivityDetector.rmsActivationThreshold,
            maximumPeak: 0)

        XCTAssertFalse(policy.shouldDiscard("Ja.", speechActivity: speech))
    }

    func testKeepsShortTextWhenAudioCrossedAnActivationThreshold() {
        let audioLevel = SpeechActivitySnapshot(
            isSpeechDetected: true,
            maximumRMS: SpeechActivityDetector.rmsActivationThreshold,
            maximumPeak: 0)

        XCTAssertFalse(policy.shouldDiscard("Ja.", speechActivity: audioLevel))
    }

    func testKeepsLongOrdinaryTextWithoutSpeechActivity() {
        let noSpeech = SpeechActivitySnapshot(isSpeechDetected: false, maximumRMS: 0, maximumPeak: 0)

        XCTAssertFalse(
            policy.shouldDiscard(
                "Dieser längere Text wird ohne erkannte Sprachaktivität aufbewahrt.",
                speechActivity: noSpeech))
    }
}
