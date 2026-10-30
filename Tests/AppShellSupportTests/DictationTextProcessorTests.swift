import AIProcessingCore
import XCTest
@testable import AppShellSupport

final class DictationTextProcessorTests: XCTestCase {
    func testNormalizeCollapsesWhitespaceAndNewlines() {
        XCTAssertEqual(
            DictationTextProcessor().normalize("  Hallo\n  Cortexa   Welt  "),
            "Hallo Cortexa Welt")
    }

    func testSanitizeRemovesInlineAndStandaloneAudioArtifacts() {
        let processor = DictationTextProcessor()

        XCTAssertEqual(
            processor.sanitize("Hallo (music) Welt", stage: .final),
            "Hallo Welt")
        XCTAssertEqual(processor.sanitize("[silence]", stage: .final), "")
    }

    func testLiveSanitizationRemovesShortArtifactLabelsButKeepsFinalText() {
        let processor = DictationTextProcessor()

        XCTAssertEqual(processor.sanitize("(cough)", stage: .live), "")
        XCTAssertEqual(processor.sanitize("coughing", stage: .live), "coughing")
        XCTAssertEqual(processor.sanitize("coughing", stage: .final), "coughing")
    }
}
