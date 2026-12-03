#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class PersonalDictionaryControllerTests: XCTestCase {
    func testLoadDictionaryProjectsPersistedSnapshot() {
        let snapshot = PersonalDictionarySnapshot(
            terms: [DictionaryTerm(term: "Cortexa", category: .companyJargon, source: .manual)],
            reviewQueue: [DictionaryReviewCandidate(proposedTerm: "WisprLocal")]
        )
        let store = StubPersonalDictionaryStore(loadResult: .success(snapshot))
        let state = ControllerTestState()
        let controller = makeController(store: store, state: state)

        controller.loadDictionary()

        XCTAssertEqual(controller.dictionaryTerms, snapshot.terms)
        XCTAssertEqual(controller.dictionaryReviewQueue, snapshot.reviewQueue)
        XCTAssertEqual(state.events, ["diagnostic:Dictionary geladen: 1 Begriffe, 1 Vorschläge"])
    }

    func testAutoAddSettingPersistsAndControlsCandidateAdmission() {
        let suiteName = "PersonalDictionaryControllerTests.auto-add.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.set(true, forKey: MacAppPreferencesStore.Keys.dictionaryAutoAddEnabled)
        let state = ControllerTestState()
        let controller = PersonalDictionaryController(
            dictionaryStore: StubPersonalDictionaryStore(),
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults),
            initialDictionaryAutoAddEnabled: true,
            appendDiagnostic: { state.events.append("diagnostic:\($0)") },
            appendAudit: { state.events.append("audit:\($0)") },
            fileDialogPresenter: StubDictionaryFileDialog())
        let event = FinalTranscriptEvent(
            text: "Heute traf ich Leon Stadler bei Cortexa.",
            languageCode: "de",
            mode: .finalize,
            deliveryOutcome: .historyOnlyNoTarget)

        controller.setDictionaryAutoAddEnabled(false)
        controller.handleDictionaryCandidatesIfNeeded(from: event)
        XCTAssertTrue(controller.dictionaryReviewQueue.isEmpty)
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.dictionaryAutoAddEnabled) as? Bool,
            false)

        controller.setDictionaryAutoAddEnabled(true)
        controller.handleDictionaryCandidatesIfNeeded(from: event)

        XCTAssertTrue(controller.dictionaryReviewQueue.contains {
            $0.proposedTerm == "Leon Stadler" && $0.languageCode == "de"
        })
        XCTAssertEqual(
            userDefaults.object(forKey: MacAppPreferencesStore.Keys.dictionaryAutoAddEnabled) as? Bool,
            true)
    }

    func testLoadFailureClearsBothCollectionsAndReportsDiagnostic() {
        let store = StubPersonalDictionaryStore(
            loadResult: .failure(NSError(domain: "dictionary", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "read failed"
            ]))
        )
        let state = ControllerTestState()
        let controller = makeController(store: store, state: state)
        controller.addDictionaryTerm("Before", category: .custom)
        state.events.removeAll()

        controller.loadDictionary()

        XCTAssertTrue(controller.dictionaryTerms.isEmpty)
        XCTAssertTrue(controller.dictionaryReviewQueue.isEmpty)
        XCTAssertEqual(state.events, ["diagnostic:Dictionary-Load fehlgeschlagen: read failed"])
    }

    func testAddUsesLanguageAndDiacriticInsensitiveDuplicateKeyAndRemovesSuggestion() {
        let store = StubPersonalDictionaryStore()
        let state = ControllerTestState()
        let controller = makeController(store: store, state: state)

        controller.queueDictionaryCandidate("ecole", category: .custom, languageCode: "de")
        XCTAssertEqual(controller.dictionaryReviewQueue.count, 1)

        controller.addDictionaryTerm("École", category: .personalTerm, languageCode: "de")
        XCTAssertTrue(controller.dictionaryReviewQueue.isEmpty)
        XCTAssertEqual(controller.dictionaryTerms.count, 1)

        controller.addDictionaryTerm("ecole", category: .personalTerm, languageCode: "DE")
        XCTAssertEqual(controller.dictionaryTerms.count, 1)
        XCTAssertEqual(state.events.last, "diagnostic:Dictionary: Begriff bereits vorhanden.")

        controller.addDictionaryTerm("ecole", category: .personalTerm, languageCode: "en")
        XCTAssertEqual(controller.dictionaryTerms.count, 2)
        XCTAssertEqual(store.saveCalls.count, 3)
    }

    func testUpdatePreservesIdentityCreationDateAndSource() {
        let createdAt = Date(timeIntervalSince1970: 1_234)
        let term = DictionaryTerm(
            term: "Cortexa",
            category: .companyJargon,
            source: .auto,
            languageCode: "de",
            createdAt: createdAt
        )
        let store = StubPersonalDictionaryStore(loadResult: .success(
            PersonalDictionarySnapshot(terms: [term], reviewQueue: [])
        ))
        let controller = makeController(store: store, state: ControllerTestState())
        controller.loadDictionary()

        controller.updateDictionaryTerm(
            termID: term.id,
            term: " Cortexa App ",
            category: .custom,
            languageCode: " en "
        )

        let updated = controller.dictionaryTerms.first
        XCTAssertNotNil(updated)
        XCTAssertEqual(updated?.id, term.id)
        XCTAssertEqual(updated?.term, "Cortexa App")
        XCTAssertEqual(updated?.category, .custom)
        XCTAssertEqual(updated?.source, .auto)
        XCTAssertEqual(updated?.languageCode, "en")
        XCTAssertEqual(updated?.createdAt, createdAt)
    }

    func testApprovalPromotesCandidateAndPersistsQueueRemoval() {
        let store = StubPersonalDictionaryStore()
        let controller = makeController(store: store, state: ControllerTestState())
        controller.queueDictionaryCandidate("Leon Stadler", category: .personName, languageCode: "de")
        let candidate = controller.dictionaryReviewQueue[0]
        controller.approveDictionaryCandidate(candidate.id)

        XCTAssertEqual(controller.dictionaryTerms.count, 1)
        XCTAssertEqual(controller.dictionaryTerms[0].term, "Leon Stadler")
        XCTAssertEqual(controller.dictionaryTerms[0].source, .auto)
        XCTAssertEqual(controller.dictionaryTerms[0].languageCode, "de")
        XCTAssertTrue(controller.dictionaryReviewQueue.isEmpty)
        XCTAssertEqual(store.saveCalls.count, 2)
        XCTAssertEqual(store.saveCalls.last?.terms.count, 1)
        XCTAssertTrue(store.saveCalls.last?.reviewQueue.isEmpty == true)
    }

    func testSaveFailureKeepsInMemoryMutationAndReportsWithoutAudit() {
        let store = StubPersonalDictionaryStore()
        store.saveError = NSError(domain: "dictionary", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "write failed"
        ])
        let state = ControllerTestState()
        let controller = makeController(store: store, state: state)

        controller.addDictionaryTerm("Cortexa", category: .companyJargon)

        XCTAssertEqual(controller.dictionaryTerms.map(\.term), ["Cortexa"])
        XCTAssertEqual(state.events, ["diagnostic:Dictionary-Save fehlgeschlagen: write failed"])
        XCTAssertTrue(store.saveCalls.isEmpty)
    }

    func testImportAndExportPreserveSnapshotAndDiagnosticAuditOrder() {
        let imported = PersonalDictionarySnapshot(
            terms: [DictionaryTerm(term: "Cortexa", category: .companyJargon, source: .manual)],
            reviewQueue: [DictionaryReviewCandidate(proposedTerm: "WisprLocal")]
        )
        let importURL = URL(fileURLWithPath: "/tmp/import-dictionary.json")
        let exportURL = URL(fileURLWithPath: "/tmp/export-dictionary.json")
        let store = StubPersonalDictionaryStore(importResult: .success(imported))
        let dialog = StubDictionaryFileDialog(importURL: importURL, exportURL: exportURL)
        let state = ControllerTestState()
        let controller = makeController(store: store, state: state, dialog: dialog)

        controller.importDictionaryFromJSON()
        XCTAssertEqual(controller.dictionaryTerms, imported.terms)
        XCTAssertEqual(controller.dictionaryReviewQueue, imported.reviewQueue)
        XCTAssertEqual(state.events, [
            "diagnostic:Dictionary importiert: 1 Begriffe, 1 Vorschläge",
            "audit:dictionary.import path=/tmp/import-dictionary.json"
        ])

        state.events.removeAll()
        controller.exportDictionaryToJSON()
        XCTAssertEqual(store.exportCalls.count, 1)
        XCTAssertEqual(store.exportCalls[0].snapshot, imported)
        XCTAssertEqual(store.exportCalls[0].url, exportURL)
        XCTAssertEqual(state.events, [
            "diagnostic:Dictionary exportiert: 1 Begriffe",
            "audit:dictionary.export path=/tmp/export-dictionary.json"
        ])
    }

    private func makeController(
        store: StubPersonalDictionaryStore,
        state: ControllerTestState,
        dialog: StubDictionaryFileDialog? = nil
    ) -> PersonalDictionaryController {
        PersonalDictionaryController(
            dictionaryStore: store,
            preferencesStore: MacAppPreferencesStore(userDefaults: .standard),
            initialDictionaryAutoAddEnabled: false,
            appendDiagnostic: { state.events.append("diagnostic:\($0)") },
            appendAudit: { state.events.append("audit:\($0)") },
            fileDialogPresenter: dialog ?? StubDictionaryFileDialog()
        )
    }
}

private final class StubPersonalDictionaryStore: PersonalDictionaryStoring {
    var loadResult: Result<PersonalDictionarySnapshot, Error>
    var importResult: Result<PersonalDictionarySnapshot, Error>
    var saveError: Error?
    private(set) var saveCalls: [(terms: [DictionaryTerm], reviewQueue: [DictionaryReviewCandidate])] = []
    private(set) var importURLs: [URL] = []
    private(set) var exportCalls: [(snapshot: PersonalDictionarySnapshot, url: URL)] = []

    init(
        loadResult: Result<PersonalDictionarySnapshot, Error> = .success(
            PersonalDictionarySnapshot(terms: [], reviewQueue: [])
        ),
        importResult: Result<PersonalDictionarySnapshot, Error> = .success(
            PersonalDictionarySnapshot(terms: [], reviewQueue: [])
        )
    ) {
        self.loadResult = loadResult
        self.importResult = importResult
    }

    func load() throws -> PersonalDictionarySnapshot {
        try loadResult.get()
    }

    func save(terms: [DictionaryTerm], reviewQueue: [DictionaryReviewCandidate]) throws {
        if let saveError {
            throw saveError
        }
        saveCalls.append((terms, reviewQueue))
    }

    func importSnapshot(from sourceURL: URL) throws -> PersonalDictionarySnapshot {
        importURLs.append(sourceURL)
        return try importResult.get()
    }

    func exportSnapshot(_ snapshot: PersonalDictionarySnapshot, to destinationURL: URL) throws {
        exportCalls.append((snapshot, destinationURL))
    }
}

@MainActor
private struct StubDictionaryFileDialog: DictionaryFileDialogPresenting {
    var importURL: URL?
    var exportURL: URL?

    init(importURL: URL? = nil, exportURL: URL? = nil) {
        self.importURL = importURL
        self.exportURL = exportURL
    }

    func chooseDictionaryImportURL() -> URL? {
        importURL
    }

    func chooseDictionaryExportURL() -> URL? {
        exportURL
    }
}

@MainActor
private final class ControllerTestState {
    var events: [String] = []
}
#endif
