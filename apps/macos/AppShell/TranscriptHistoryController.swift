import AppKit
import Foundation

private enum HistoryMigrationError: Error, LocalizedError {
    case incompleteImport(Int)

    var errorDescription: String? {
        switch self {
        case let .incompleteImport(count):
            return "Die alte History kann nicht entfernt werden: Für \(count) Einträge fehlt noch ein bestätigter SQLite-Datensatz."
        }
    }
}

protocol HistoryClipboardWriting: AnyObject {
    @discardableResult
    func clearContents() -> Int

    @discardableResult
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
}

final class SystemHistoryClipboard: HistoryClipboardWriting {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    @discardableResult
    func clearContents() -> Int {
        pasteboard.clearContents()
    }

    @discardableResult
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        pasteboard.setString(string, forType: type)
    }
}

@MainActor
final class TranscriptHistoryController {
    private let historyStore: TranscriptHistoryStoring
    private let clipboard: HistoryClipboardWriting
    private let currentTranscriptHistory: () -> [TranscriptHistoryEntry]
    private let setTranscriptHistory: ([TranscriptHistoryEntry]) -> Void
    private let currentHistoryRetentionPolicy: () -> HistoryRetentionPolicy
    private let deletePersistentJob: (UUID) throws -> Void
    private let loadPersistentHistory: () throws -> [TranscriptHistoryEntry]
    private let importLegacyHistory: ([TranscriptHistoryEntry]) throws -> Int
    private let retireLegacyHistory: () throws -> Void
    private let appendDiagnostic: (String) -> Void
    private let appendAudit: (String) -> Void

    init(
        historyStore: TranscriptHistoryStoring,
        clipboard: HistoryClipboardWriting = SystemHistoryClipboard(),
        currentTranscriptHistory: @escaping () -> [TranscriptHistoryEntry],
        setTranscriptHistory: @escaping ([TranscriptHistoryEntry]) -> Void,
        currentHistoryRetentionPolicy: @escaping () -> HistoryRetentionPolicy,
        deletePersistentJob: @escaping (UUID) throws -> Void = { _ in },
        loadPersistentHistory: @escaping () throws -> [TranscriptHistoryEntry] = { [] },
        importLegacyHistory: @escaping ([TranscriptHistoryEntry]) throws -> Int,
        retireLegacyHistory: @escaping () throws -> Void,
        appendDiagnostic: @escaping (String) -> Void,
        appendAudit: @escaping (String) -> Void
    ) {
        self.historyStore = historyStore
        self.clipboard = clipboard
        self.currentTranscriptHistory = currentTranscriptHistory
        self.setTranscriptHistory = setTranscriptHistory
        self.currentHistoryRetentionPolicy = currentHistoryRetentionPolicy
        self.deletePersistentJob = deletePersistentJob
        self.loadPersistentHistory = loadPersistentHistory
        self.importLegacyHistory = importLegacyHistory
        self.retireLegacyHistory = retireLegacyHistory
        self.appendDiagnostic = appendDiagnostic
        self.appendAudit = appendAudit
    }

    func loadHistory() {
        var retainedLegacyEntries: [TranscriptHistoryEntry]?
        do {
            let savedEntries = try historyStore.load()
            retainedLegacyEntries = savedEntries
            let importedCount = try importLegacyHistory(savedEntries)
            let persistentEntries = try loadPersistentHistory()
            let persistentIDs = Set(persistentEntries.map(\.id))
            let missingLegacyIDs = savedEntries.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.id)
                .filter { !persistentIDs.contains($0) }
            guard missingLegacyIDs.isEmpty else {
                throw HistoryMigrationError.incompleteImport(missingLegacyIDs.count)
            }
            try retireLegacyHistory()
            let savedIDs = Set(savedEntries.map(\.id))
            let recoveredEntries = persistentEntries.filter { !savedIDs.contains($0.id) }
            let mergedEntries = persistentEntries.sorted {
                if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
                return $0.createdAt > $1.createdAt
            }
            setTranscriptHistory(mergedEntries)
            if importedCount > 0 {
                appendDiagnostic("\(importedCount) Einträge aus der bisherigen History dauerhaft übernommen.")
            }
            if !recoveredEntries.isEmpty {
                appendDiagnostic("\(recoveredEntries.count) abgeschlossene Diktate aus dem Job-Speicher wiederhergestellt.")
            }
            pruneHistoryIfNeeded()
            appendDiagnostic("History geladen: \(currentTranscriptHistory().count)")
        } catch {
            appendDiagnostic("History-Load fehlgeschlagen: \(error.localizedDescription)")
            let legacyEntries = retainedLegacyEntries ?? []
            do {
                let persistentEntries = try loadPersistentHistory()
                let legacyIDs = Set(legacyEntries.map(\.id))
                let visibleEntries = legacyEntries + persistentEntries.filter { !legacyIDs.contains($0.id) }
                setTranscriptHistory(visibleEntries.sorted {
                    if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
                    return $0.createdAt > $1.createdAt
                })
                if !legacyEntries.isEmpty && !persistentEntries.isEmpty {
                    appendDiagnostic("Alte und gespeicherte History werden gemeinsam angezeigt. Bei gleicher ID bleibt die gespeicherte Version in SQLite erhalten; der Abgleich ist offen.")
                }
            } catch {
                appendDiagnostic("Gespeicherte History konnte ebenfalls nicht geladen werden: \(error.localizedDescription)")
                setTranscriptHistory(legacyEntries)
            }
        }
    }

    func pruneHistoryIfNeeded() {
        let oldEntries = currentTranscriptHistory()
        let remaining = applyingRetentionAndLimit(to: oldEntries)
        guard remaining != oldEntries else { return }
        setTranscriptHistory(remaining)
        appendDiagnostic(
            "History bereinigt: \(remaining.count) Einträge verbleiben; fehlgeschlagene Löschungen bleiben erhalten."
        )
    }

    func handleFinalTranscript(_ event: FinalTranscriptEvent) {
        let trimmed = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let entry = TranscriptHistoryEntry(
            id: event.jobID ?? UUID(),
            text: trimmed,
            languageCode: event.languageCode,
            mode: event.mode == .streaming ? "streaming" : "finalize"
        )

        var entries = currentTranscriptHistory()
        entries.insert(entry, at: 0)
        entries = applyingRetentionAndLimit(to: entries)
        setTranscriptHistory(entries)
        appendDiagnostic("History gespeichert (\(currentTranscriptHistory().count) Einträge)")
        switch event.deliveryOutcome {
        case .inserted:
            appendDiagnostic("Finales Transkript eingefügt.")
        case .copiedToClipboard:
            appendDiagnostic("Finales Transkript in die Zwischenablage kopiert.")
        case .historyOnlyNoTarget:
            appendDiagnostic("Finales Transkript ohne Ziel nur in der History gespeichert.")
        case .failed(let reason):
            appendDiagnostic("Finales Transkript konnte nicht zugestellt werden: \(reason)")
        }
        appendAudit(
            "transcript.final language=\(event.languageCode) mode=\(entry.mode) chars=\(trimmed.count)"
        )
    }

    func copyHistoryEntry(_ entry: TranscriptHistoryEntry) {
        clipboard.clearContents()
        clipboard.setString(entry.text, forType: .string)
        appendDiagnostic("History-Eintrag kopiert: \(entry.id.uuidString.prefix(8))")
    }

    func copyAllHistoryToClipboard() {
        let joined =
            currentTranscriptHistory()
            .reversed()
            .map {
                "[\(Self.displayDate($0.createdAt))] [\($0.mode)] [\($0.languageCode)] \($0.text)"
            }
            .joined(separator: "\n")

        guard !joined.isEmpty else { return }

        clipboard.clearContents()
        clipboard.setString(joined, forType: .string)
        appendDiagnostic("Gesamte History in Zwischenablage kopiert")
    }

    func exportHistoryAsText() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "wispr-transcript-history.txt"
        Self.configureSavePanel(panel, titleKey: "filepanel.export.history.title")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try historyStore.exportText(entries: currentTranscriptHistory(), to: url)
            appendDiagnostic("History exportiert")
            appendAudit("history.export path=\(url.path)")
        } catch {
            appendDiagnostic("History-Export fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func removeHistoryEntry(_ entryID: UUID) {
        let entries = currentTranscriptHistory()
        guard let target = entries.first(where: { $0.id == entryID }) else { return }
        do {
            try deletePersistentJob(target.id)
        } catch {
            appendDiagnostic("History-Eintrag \(target.id.uuidString) konnte nicht vollständig gelöscht werden: \(error.localizedDescription)")
            return
        }
        setTranscriptHistory(entries.filter { $0.id != entryID })
    }

    func clearHistory() {
        let remaining = deletingPersistentJobs(for: currentTranscriptHistory())
        setTranscriptHistory(remaining)
        if remaining.isEmpty {
            appendDiagnostic("History geleert")
            appendAudit("history.clear")
        } else {
            appendDiagnostic("History teilweise geleert; \(remaining.count) Einträge mit Löschfehlern bleiben erhalten.")
            appendAudit("history.clear partial failures=\(remaining.count)")
        }
    }

    private func applyingRetentionAndLimit(to entries: [TranscriptHistoryEntry]) -> [TranscriptHistoryEntry] {
        let retentionEligible: [TranscriptHistoryEntry]
        if let retainedDays = currentHistoryRetentionPolicy().retainedDays {
            let cutoff = Calendar.current.date(
                byAdding: .day,
                value: -retainedDays,
                to: Date()
            ) ?? .distantPast
            retentionEligible = entries.filter { $0.createdAt >= cutoff }
        } else {
            retentionEligible = entries
        }

        let selectedIDs = Set(retentionEligible.prefix(500).map(\.id))
        let kept = entries.filter { selectedIDs.contains($0.id) }
        let candidates = entries.filter { !selectedIDs.contains($0.id) }
        guard !candidates.isEmpty else { return kept }

        let failed = deletingPersistentJobs(for: candidates)
        return kept + failed
    }

    private func deletingPersistentJobs(for entries: [TranscriptHistoryEntry]) -> [TranscriptHistoryEntry] {
        var failed: [TranscriptHistoryEntry] = []
        for entry in entries {
            do {
                try deletePersistentJob(entry.id)
            } catch {
                failed.append(entry)
                appendDiagnostic(
                    "Verknüpfter Diktatjob \(entry.id.uuidString) konnte nicht gelöscht werden: \(error.localizedDescription)"
                )
            }
        }
        return failed
    }

    private static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }

    private static func localizedFilePanelString(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    private static func configureSavePanel(_ panel: NSSavePanel, titleKey: String) {
        panel.title = localizedFilePanelString(titleKey)
        panel.prompt = localizedFilePanelString("filepanel.save.prompt")
    }
}
