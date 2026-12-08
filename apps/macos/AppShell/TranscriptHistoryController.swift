import AppKit
import Combine
import Foundation
import JobPersistence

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
final class TranscriptHistoryController: ObservableObject {
    @Published private(set) var transcriptHistory: [TranscriptHistoryEntry]

    private let historyLoader: TranscriptHistoryLoader
    private let historyStore: TranscriptHistoryStoring
    private let clipboard: HistoryClipboardWriting
    private let currentHistoryRetentionPolicy: () -> HistoryRetentionPolicy
    private let deletePersistentJob: (UUID) throws -> Void
    private let historyDeletionApplied: @MainActor (Set<UUID>, [TranscriptHistoryEntry]) -> Void
    private let appendDiagnostic: @MainActor (String) -> Void
    private let appendAudit: (String) -> Void
    private var unconfirmedFinalEntries: [UUID: TranscriptHistoryEntry] = [:]
    private var activeHistoryLoadCount = 0

    init(
        historyLoader: TranscriptHistoryLoader,
        historyStore: TranscriptHistoryStoring,
        clipboard: HistoryClipboardWriting = SystemHistoryClipboard(),
        initialTranscriptHistory: [TranscriptHistoryEntry],
        currentHistoryRetentionPolicy: @escaping () -> HistoryRetentionPolicy,
        deletePersistentJob: @escaping (UUID) throws -> Void = { _ in },
        historyDeletionApplied: @escaping @MainActor (Set<UUID>, [TranscriptHistoryEntry]) -> Void,
        appendDiagnostic: @escaping @MainActor (String) -> Void,
        appendAudit: @escaping (String) -> Void
    ) {
        self.transcriptHistory = initialTranscriptHistory
        self.historyLoader = historyLoader
        self.historyStore = historyStore
        self.clipboard = clipboard
        self.currentHistoryRetentionPolicy = currentHistoryRetentionPolicy
        self.deletePersistentJob = deletePersistentJob
        self.historyDeletionApplied = historyDeletionApplied
        self.appendDiagnostic = appendDiagnostic
        self.appendAudit = appendAudit
    }

    func loadHistory() async {
        historyLoadGeneration &+= 1
        await loadHistory(requestedGeneration: historyLoadGeneration)
    }

    func requestHistoryReload() {
        historyLoadGeneration &+= 1
        let requestedGeneration = historyLoadGeneration
        Task { await loadHistory(requestedGeneration: requestedGeneration) }
    }

    private func loadHistory(requestedGeneration: UInt64) async {
        activeHistoryLoadCount += 1
        defer { activeHistoryLoadCount -= 1 }
        let result = await historyLoader.load(
            retentionPolicy: currentHistoryRetentionPolicy(),
            now: Date()
        )
        guard requestedGeneration == historyLoadGeneration else { return }
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { !result.deletedEntryIDs.contains($0.key) }
        transcriptHistory = Self.merging(
            canonicalEntries: result.entries,
            recentEntries: Array(unconfirmedFinalEntries.values)
        )
        let visibleIDs = Set(transcriptHistory.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { visibleIDs.contains($0.key) }
        if !result.deletedEntryIDs.isEmpty {
            historyDeletionApplied(result.deletedEntryIDs, transcriptHistory)
        }
        result.diagnostics.forEach(appendDiagnostic)
    }

    func pruneHistoryIfNeeded() {
        requestHistoryReload()
    }

    func handleFinalTranscript(_ event: FinalTranscriptEvent) {
        let trimmed = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let entry = TranscriptHistoryEntry(
            id: event.jobID ?? UUID(),
            text: trimmed,
            languageCode: event.languageCode,
            mode: event.mode == .streaming ? "streaming" : "finalize",
            deliveryStatus: event.deliveryOutcome.persistedStatus,
            deliveryFailureDetail: event.deliveryOutcome.persistedFailureDetail
        )

        var entries = transcriptHistory
        entries.insert(entry, at: 0)
        entries = applyingRetentionAndLimit(to: entries)
        transcriptHistory = entries
        if activeHistoryLoadCount > 0 && entries.contains(where: { $0.id == entry.id }) {
            unconfirmedFinalEntries[entry.id] = entry
        }
        appendDiagnostic("History gespeichert (\(transcriptHistory.count) Einträge)")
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
            transcriptHistory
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
            try historyStore.exportText(entries: transcriptHistory, to: url)
            appendDiagnostic("History exportiert")
            appendAudit("history.export path=\(url.path)")
        } catch {
            appendDiagnostic("History-Export fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func removeHistoryEntry(_ entryID: UUID) {
        let entries = transcriptHistory
        guard let target = entries.first(where: { $0.id == entryID }) else { return }
        invalidatePendingHistoryLoads()
        do {
            try deletePersistentJob(target.id)
        } catch {
            appendDiagnostic("History-Eintrag \(target.id.uuidString) konnte nicht vollständig gelöscht werden: \(error.localizedDescription)")
            return
        }
        unconfirmedFinalEntries.removeValue(forKey: target.id)
        transcriptHistory = entries.filter { $0.id != entryID }
        historyDeletionApplied([entryID], transcriptHistory)
    }

    func clearHistory() {
        invalidatePendingHistoryLoads()
        guard activeHistoryLoadCount == 0 else {
            let requestedGeneration = historyLoadGeneration
            Task { await clearHistory(requestedGeneration: requestedGeneration) }
            return
        }
        let previousEntries = transcriptHistory
        let remaining = deletingPersistentJobs(for: previousEntries)
        transcriptHistory = remaining
        let remainingIDs = Set(remaining.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { remainingIDs.contains($0.key) }
        let deletedIDs = Set(previousEntries.map(\.id)).subtracting(remainingIDs)
        historyDeletionApplied(deletedIDs, remaining)
        reportClearResult(remaining: remaining)
    }

    private func clearHistory(requestedGeneration: UInt64) async {
        activeHistoryLoadCount += 1
        defer { activeHistoryLoadCount -= 1 }
        let result = await historyLoader.clear(now: Date())
        guard requestedGeneration == historyLoadGeneration else { return }
        let persistedIDs = Set(result.entries.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter {
            !persistedIDs.contains($0.key) && !result.deletedEntryIDs.contains($0.key)
        }
        transcriptHistory = Self.merging(
            canonicalEntries: result.entries,
            recentEntries: Array(unconfirmedFinalEntries.values)
        )
        let visibleIDs = Set(transcriptHistory.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { visibleIDs.contains($0.key) }
        historyDeletionApplied(result.deletedEntryIDs, transcriptHistory)
        result.diagnostics.forEach(appendDiagnostic)
        reportClearResult(remaining: result.entries)
    }

    private func reportClearResult(remaining: [TranscriptHistoryEntry]) {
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
                unconfirmedFinalEntries.removeValue(forKey: entry.id)
            } catch {
                failed.append(entry)
                appendDiagnostic(
                    "Verknüpfter Diktatjob \(entry.id.uuidString) konnte nicht gelöscht werden: \(error.localizedDescription)"
                )
            }
        }
        return failed
    }

    private var historyLoadGeneration: UInt64 = 0

    private func invalidatePendingHistoryLoads() {
        historyLoadGeneration &+= 1
    }

    private static func merging(
        canonicalEntries: [TranscriptHistoryEntry],
        recentEntries: [TranscriptHistoryEntry]
    ) -> [TranscriptHistoryEntry] {
        let canonicalIDs = Set(canonicalEntries.map(\.id))
        let recentByID = Dictionary(uniqueKeysWithValues: recentEntries.map { ($0.id, $0) })
        let canonicalWithRecentDelivery = canonicalEntries.map { canonical in
            guard let recent = recentByID[canonical.id] else { return canonical }
            guard recent.createdAt >= canonical.createdAt else { return canonical }
            return TranscriptHistoryEntry(
                id: canonical.id,
                createdAt: recent.createdAt,
                text: recent.text,
                languageCode: recent.languageCode,
                mode: recent.mode,
                deliveryStatus: recent.deliveryStatus,
                deliveryFailureDetail: recent.deliveryFailureDetail)
        }
        return (canonicalWithRecentDelivery + recentEntries.filter { !canonicalIDs.contains($0.id) })
            .sorted {
                if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
                return $0.createdAt > $1.createdAt
            }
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
