#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class MacAppStateLifecycleAndContextFacadeTests: XCTestCase {
    func testContextWindowUsesUTF16CursorAndRejectsInvalidOffsets() {
        let text = "ab😀cdef"
        XCTAssertEqual(MacAppStateContextSuggestionFacade.contextWindow(
            in: text, cursorLocation: 4, maxLength: 4), "b😀cd")
        XCTAssertNil(MacAppStateContextSuggestionFacade.contextWindow(
            in: text, cursorLocation: 3, maxLength: 4))
        XCTAssertNil(MacAppStateContextSuggestionFacade.contextWindow(
            in: text, cursorLocation: 100, maxLength: 4))
        XCTAssertNil(MacAppStateContextSuggestionFacade.contextWindow(
            in: text, cursorLocation: -1, maxLength: 4))
        XCTAssertNil(MacAppStateContextSuggestionFacade.contextWindow(
            in: text, cursorLocation: 4, maxLength: 0))
        XCTAssertNil(MacAppStateContextSuggestionFacade.contextWindow(
            in: "ae\u{301}bc", cursorLocation: 2, maxLength: 4))
        XCTAssertEqual(MacAppStateContextSuggestionFacade.contextWindow(
            in: "ae\u{301}bc", cursorLocation: 3, maxLength: Int.max), "ae\u{301}bc")
        XCTAssertEqual(MacAppStateContextSuggestionFacade.contextWindow(
            in: "abcdefgh", cursorLocation: 4, maxLength: 4), "cdef")
    }

    func testUpdaterStateSnapshotReflectsConfiguredUpdater() {
        let configuration = MacAppConfiguration(
            sparkleFeedURL: URL(string: "https://example.com/appcast.xml"),
            sparklePublicEDKey: "public-ed-key"
        )
        let facade = MacAppStateLifecyclePolicyFacade(
            appConfiguration: configuration,
            appendDiagnostic: { _ in }
        )

        let snapshot = facade.updaterStateSnapshot()

        XCTAssertTrue(snapshot.configured)
        XCTAssertEqual(snapshot.feedURLText, "https://example.com/appcast.xml")
        XCTAssertEqual(snapshot.statusText, "Updater konfiguriert")
    }

    func testUpdaterStateSnapshotTracksControllerCheckingAndReadyStates() async {
        let configuration = MacAppConfiguration(
            sparkleFeedURL: URL(string: "https://github.com/acme/Cortexa/releases/download/appcast.xml"),
            sparklePublicEDKey: "public-ed-key")
        let controller = SparkleUpdaterController(
            configuration: configuration,
            checkForUpdatesOperation: {},
            stateResetDelayNanoseconds: 1_000_000)
        let facade = makeLifecycleFacade(configuration: configuration)
        facade.bindUpdater(controller)

        XCTAssertEqual(facade.updaterStateSnapshot().statusText, controller.statusText)
        XCTAssertEqual(
            facade.updaterStateSnapshot().feedURLText,
            "GitHub Releases Appcast: https://github.com/acme/Cortexa/releases/download/appcast.xml")
        controller.checkForUpdates()
        XCTAssertEqual(controller.state, .checking)
        XCTAssertEqual(facade.updaterStateSnapshot().statusText, controller.statusText)

        try? await Task.sleep(nanoseconds: 10_000_000)

        XCTAssertEqual(controller.state, .ready)
        XCTAssertEqual(facade.updaterStateSnapshot().statusText, controller.statusText)
    }

    func testUpdaterStateSnapshotKeepsUnconfiguredUpdaterUnavailable() {
        let configuration = MacAppConfiguration(
            sparkleFeedURL: nil,
            sparklePublicEDKey: nil)
        let controller = SparkleUpdaterController(
            configuration: configuration,
            checkForUpdatesOperation: {})
        let facade = makeLifecycleFacade(configuration: configuration)
        facade.bindUpdater(controller)

        let snapshot = facade.updaterStateSnapshot()

        XCTAssertFalse(snapshot.configured)
        XCTAssertEqual(snapshot.feedURLText, "")
        XCTAssertEqual(snapshot.statusText, controller.statusText)
    }

    func testBuildDictionaryHintPromptFiltersTermsForSelectedLanguage() {
        let german = DictionaryTerm(
            term: "WisprLocal",
            category: .companyJargon,
            source: .manual,
            languageCode: "de"
        )
        let english = DictionaryTerm(
            term: "Prompt",
            category: .custom,
            source: .manual,
            languageCode: "en"
        )

        let prompt = MacAppStateContextSuggestionFacade.buildDictionaryHintPrompt(
            selectedLanguage: .german,
            dictionaryTerms: [german, english]
        )

        XCTAssertEqual(prompt, "Preferred terms: WisprLocal")
    }

    private func makeLifecycleFacade(configuration: MacAppConfiguration)
        -> MacAppStateLifecyclePolicyFacade
    {
        MacAppStateLifecyclePolicyFacade(
            appConfiguration: configuration,
            appendDiagnostic: { _ in })
    }
}
#endif
