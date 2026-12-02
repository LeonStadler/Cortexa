import ASRCore
import XCTest
@testable import AppShellSupport

final class VisibleMenuBarLanguagePolicyTests: XCTestCase {
    func testNormalizationFiltersUnsupportedCodesAndPreservesOrderAndDuplicates() {
        let english = DictationLanguage.english.rawValue
        let german = DictationLanguage.german.rawValue

        XCTAssertEqual(
            VisibleMenuBarLanguagePolicy.normalize([english, "unsupported", german, english]),
            [english, german, english])
    }

    func testNormalizationExcludesAutomaticLanguage() {
        XCTAssertFalse(
            VisibleMenuBarLanguagePolicy.normalize([DictationLanguage.auto.rawValue])
                .contains(DictationLanguage.auto.rawValue))
    }

    func testNormalizationFallsBackToEverySelectableLanguageWhenNoValidCodeRemains() {
        let selectableLanguages = DictationLanguage.allCases
            .filter { $0 != .auto }
            .map(\.rawValue)

        XCTAssertEqual(VisibleMenuBarLanguagePolicy.normalize([]), selectableLanguages)
        XCTAssertEqual(VisibleMenuBarLanguagePolicy.normalize(["unsupported"]), selectableLanguages)
    }
}
