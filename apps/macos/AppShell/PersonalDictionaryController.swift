import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

protocol DictionaryFileDialogPresenting {
    @MainActor
    func chooseDictionaryImportURL() -> URL?

    @MainActor
    func chooseDictionaryExportURL() -> URL?
}

@MainActor
struct DictionaryFileDialogPresenter: DictionaryFileDialogPresenting {
    func chooseDictionaryImportURL() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func chooseDictionaryExportURL() -> URL? {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "wispr-dictionary.json"
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

@MainActor
final class PersonalDictionaryController: ObservableObject {
    @Published private(set) var dictionaryTerms: [DictionaryTerm] = []
    @Published private(set) var dictionaryReviewQueue: [DictionaryReviewCandidate] = []
    @Published private(set) var dictionaryAutoAddEnabled: Bool

    private let dictionaryStore: PersonalDictionaryStoring
    private let preferencesStore: MacAppPreferencesStore
    private let appendDiagnostic: (String) -> Void
    private let appendAudit: (String) -> Void
    private let fileDialogPresenter: DictionaryFileDialogPresenting

    init(
        dictionaryStore: PersonalDictionaryStoring,
        preferencesStore: MacAppPreferencesStore,
        initialDictionaryAutoAddEnabled: Bool,
        appendDiagnostic: @escaping (String) -> Void,
        appendAudit: @escaping (String) -> Void,
        fileDialogPresenter: DictionaryFileDialogPresenting
    ) {
        self.dictionaryStore = dictionaryStore
        self.preferencesStore = preferencesStore
        self.dictionaryAutoAddEnabled = initialDictionaryAutoAddEnabled
        self.appendDiagnostic = appendDiagnostic
        self.appendAudit = appendAudit
        self.fileDialogPresenter = fileDialogPresenter
    }

    func setDictionaryAutoAddEnabled(_ isEnabled: Bool) {
        dictionaryAutoAddEnabled = isEnabled
        preferencesStore.save(isEnabled, forKey: MacAppPreferencesStore.Keys.dictionaryAutoAddEnabled)
    }

    func handleDictionaryCandidatesIfNeeded(from event: FinalTranscriptEvent) {
        MacAppStateContextSuggestionFacade.handleDictionaryCandidatesIfNeeded(
            isAutoAddEnabled: dictionaryAutoAddEnabled,
            event: event,
            currentReviewQueueCount: { [unowned self] in
                self.dictionaryReviewQueue.count
            },
            queueCandidate: { [unowned self] term, category, languageCode in
                self.queueDictionaryCandidate(term, category: category, languageCode: languageCode)
            },
            appendDiagnostic: { [unowned self] line in
                self.appendDiagnostic(line)
            }
        )
    }

    func addDictionaryTerm(
        _ rawTerm: String,
        category: DictionaryTermCategory,
        source: DictionaryTermSource = .manual,
        languageCode: String? = nil
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            appendDiagnostic("Dictionary: Begriff wurde nicht gespeichert (leer).")
            return
        }

        let key = Self.normalizedDictionaryKey(term, languageCode: languageCode)
        guard !dictionaryTerms.contains(where: {
            Self.normalizedDictionaryKey($0.term, languageCode: $0.languageCode) == key
        }) else {
            appendDiagnostic("Dictionary: Begriff bereits vorhanden.")
            return
        }

        dictionaryTerms = dictionaryTerms + [
            DictionaryTerm(
                term: term,
                category: category,
                source: source,
                languageCode: languageCode
            )
        ]

        dictionaryReviewQueue = dictionaryReviewQueue.filter {
            Self.normalizedDictionaryKey($0.proposedTerm, languageCode: $0.languageCode) != key
        }
        persistDictionary()
    }

    func removeDictionaryTerm(termID: UUID) {
        dictionaryTerms = dictionaryTerms.filter { $0.id != termID }
        persistDictionary()
    }

    func updateDictionaryTerm(
        termID: UUID,
        term rawTerm: String,
        category: DictionaryTermCategory,
        languageCode: String?
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            appendDiagnostic("Dictionary: Begriff wurde nicht aktualisiert (leer).")
            return
        }

        let normalizedLanguageCode = languageCode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        let updatedKey = Self.normalizedDictionaryKey(term, languageCode: normalizedLanguageCode)

        guard let existing = dictionaryTerms.first(where: { $0.id == termID }) else {
            appendDiagnostic("Dictionary: Begriff wurde nicht aktualisiert (nicht gefunden).")
            return
        }

        guard !dictionaryTerms.contains(where: { candidate in
            candidate.id != termID
                && Self.normalizedDictionaryKey(
                    candidate.term,
                    languageCode: candidate.languageCode
                ) == updatedKey
        }) else {
            appendDiagnostic("Dictionary: Begriff wurde nicht aktualisiert (Duplikat).")
            return
        }

        let updated = DictionaryTerm(
            id: existing.id,
            term: term,
            category: category,
            source: existing.source,
            languageCode: normalizedLanguageCode,
            createdAt: existing.createdAt
        )
        dictionaryTerms = dictionaryTerms.map { $0.id == termID ? updated : $0 }
        persistDictionary()
    }

    func queueDictionaryCandidate(
        _ rawTerm: String,
        category: DictionaryTermCategory = .custom,
        languageCode: String? = nil
    ) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }

        let key = Self.normalizedDictionaryKey(term, languageCode: languageCode)
        guard !dictionaryTerms.contains(where: {
            Self.normalizedDictionaryKey($0.term, languageCode: $0.languageCode) == key
        }) else { return }
        guard !dictionaryReviewQueue.contains(where: {
            Self.normalizedDictionaryKey($0.proposedTerm, languageCode: $0.languageCode) == key
        }) else { return }

        dictionaryReviewQueue = [
            DictionaryReviewCandidate(
                proposedTerm: term,
                category: category,
                languageCode: languageCode
            )
        ] + dictionaryReviewQueue
        persistDictionary()
    }

    func approveDictionaryCandidate(_ candidateID: UUID) {
        guard let candidate = dictionaryReviewQueue.first(where: { $0.id == candidateID }) else {
            return
        }

        addDictionaryTerm(
            candidate.proposedTerm,
            category: candidate.category,
            source: .auto,
            languageCode: candidate.languageCode
        )
    }

    func rejectDictionaryCandidate(_ candidateID: UUID) {
        if let rejectedCandidate = dictionaryReviewQueue.first(where: { $0.id == candidateID }) {
            MacAppStateContextSuggestionFacade.registerRejectedCandidate(
                rejectedCandidate.proposedTerm,
                languageCode: rejectedCandidate.languageCode
            )
        }
        dictionaryReviewQueue = dictionaryReviewQueue.filter { $0.id != candidateID }
        persistDictionary()
    }

    func importDictionaryFromJSON() {
        guard let url = fileDialogPresenter.chooseDictionaryImportURL() else { return }

        do {
            let snapshot = try dictionaryStore.importSnapshot(from: url)
            dictionaryTerms = snapshot.terms
            dictionaryReviewQueue = snapshot.reviewQueue
            appendDiagnostic(
                "Dictionary importiert: \(snapshot.terms.count) Begriffe, \(snapshot.reviewQueue.count) Vorschläge"
            )
            appendAudit("dictionary.import path=\(url.path)")
        } catch {
            appendDiagnostic("Dictionary-Import fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func exportDictionaryToJSON() {
        guard let url = fileDialogPresenter.chooseDictionaryExportURL() else { return }
        let snapshot = PersonalDictionarySnapshot(terms: dictionaryTerms, reviewQueue: dictionaryReviewQueue)

        do {
            try dictionaryStore.exportSnapshot(snapshot, to: url)
            appendDiagnostic("Dictionary exportiert: \(snapshot.terms.count) Begriffe")
            appendAudit("dictionary.export path=\(url.path)")
        } catch {
            appendDiagnostic("Dictionary-Export fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func loadDictionary() {
        do {
            let snapshot = try dictionaryStore.load()
            dictionaryTerms = snapshot.terms
            dictionaryReviewQueue = snapshot.reviewQueue
            appendDiagnostic(
                "Dictionary geladen: \(snapshot.terms.count) Begriffe, \(snapshot.reviewQueue.count) Vorschläge"
            )
        } catch {
            appendDiagnostic("Dictionary-Load fehlgeschlagen: \(error.localizedDescription)")
            dictionaryTerms = []
            dictionaryReviewQueue = []
        }
    }

    func persistDictionary() {
        do {
            try dictionaryStore.save(terms: dictionaryTerms, reviewQueue: dictionaryReviewQueue)
            appendAudit("dictionary.save terms=\(dictionaryTerms.count) queue=\(dictionaryReviewQueue.count)")
        } catch {
            appendDiagnostic("Dictionary-Save fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private static func normalizedDictionaryKey(_ term: String, languageCode: String?) -> String {
        let base = term
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let language = languageCode?.lowercased() ?? "_"
        return "\(language)::\(base)"
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
