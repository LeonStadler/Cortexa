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
    @Published private(set) var latestHistoryEntry: TranscriptHistoryEntry?
    @Published private(set) var hasMoreHistory = true
    @Published private(set) var isLoadingMoreHistory = false
    private var historySearchQuery = ""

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
        self.latestHistoryEntry = initialTranscriptHistory.first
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

    func loadMoreHistory() {
        guard historyLoader.browser != nil, hasMoreHistory, !isLoadingMoreHistory else { return }
        isLoadingMoreHistory = true
        let generation = historyLoadGeneration
        let offset = transcriptHistory.count
        let loader = historyLoader
        Task {
            defer { isLoadingMoreHistory = false }
            do {
                let page = try await loader.page(offset: offset, search: historySearchQuery)
                guard generation == historyLoadGeneration else { return }
                let known = Set(transcriptHistory.map(\.id))
                transcriptHistory.append(contentsOf: page.prefix(TranscriptHistoryLoader.pageSize).filter { !known.contains($0.id) })
                hasMoreHistory = page.count > TranscriptHistoryLoader.pageSize
            } catch {
                appendDiagnostic("Weitere Verlaufseinträge konnten nicht geladen werden: \(error.localizedDescription)")
            }
        }
    }

    func searchHistory(_ query: String) {
        historySearchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        historyLoadGeneration &+= 1
        let generation = historyLoadGeneration
        guard historyLoader.browser != nil else { requestHistoryReload(); return }
        let loader = historyLoader
        let search = historySearchQuery
        Task {
            do {
                let page = try await loader.page(offset: 0, search: search)
                guard generation == historyLoadGeneration else { return }
                transcriptHistory = Array(page.prefix(TranscriptHistoryLoader.pageSize))
                hasMoreHistory = page.count > TranscriptHistoryLoader.pageSize
            } catch {
                appendDiagnostic("Verlaufssuche fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    func resultRevisions(for jobID: UUID) async throws -> [DictationResultRevision] {
        try await historyLoader.revisions(jobID: jobID)
    }

    func activateResultRevision(jobID: UUID, revisionID: UUID) async throws {
        try await historyLoader.activate(jobID: jobID, revisionID: revisionID)
        requestHistoryReload()
    }

    private func loadHistory(requestedGeneration: UInt64) async {
        activeHistoryLoadCount += 1
        defer { activeHistoryLoadCount -= 1 }
        let result = await historyLoader.load(
            retentionPolicy: currentHistoryRetentionPolicy(),
            now: Date()
        )
        guard requestedGeneration == historyLoadGeneration else {
            if !result.deletedEntryIDs.isEmpty {
                reconcileSupersededDeletions(result.deletedEntryIDs)
                result.diagnostics.forEach(appendDiagnostic)
                requestHistoryReload()
            }
            return
        }
        let newestPending = unconfirmedFinalEntries.values.max { $0.createdAt < $1.createdAt }
        if let newestPending, let persisted = result.entries.first {
            latestHistoryEntry = newestPending.createdAt > persisted.createdAt ? newestPending : persisted
        } else {
            latestHistoryEntry = newestPending ?? result.entries.first
        }
        if !historySearchQuery.isEmpty, historyLoader.browser != nil {
            // Retention deletion is already committed; publish it before awaiting
            // another search that may itself be superseded.
            reconcileSupersededDeletions(result.deletedEntryIDs)
            result.diagnostics.forEach(appendDiagnostic)
            let search = historySearchQuery
            do {
                let page = try await historyLoader.page(offset: 0, search: search)
                guard requestedGeneration == historyLoadGeneration else { return }
                transcriptHistory = Array(page.prefix(TranscriptHistoryLoader.pageSize))
                hasMoreHistory = page.count > TranscriptHistoryLoader.pageSize
            } catch {
                appendDiagnostic("Verlaufssuche fehlgeschlagen: \(error.localizedDescription)")
            }
            return
        }
        hasMoreHistory = historyLoader.browser != nil && result.entries.count >= TranscriptHistoryLoader.pageSize
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { !result.deletedEntryIDs.contains($0.key) }
        transcriptHistory = Self.merging(
            canonicalEntries: result.entries,
            recentEntries: Array(unconfirmedFinalEntries.values)
        )
        let confirmed = Set(result.entries.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { !confirmed.contains($0.key) }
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
            id: event.jobID ?? UUID(), text: trimmed, languageCode: event.languageCode,
            mode: event.mode == .streaming ? "streaming" : "finalize",
            deliveryStatus: event.deliveryOutcome.persistedStatus,
            deliveryFailureDetail: event.deliveryOutcome.persistedFailureDetail)
        latestHistoryEntry = entry
        if !historySearchQuery.isEmpty, historyLoader.browser != nil {
            requestHistoryReload()
        } else {
            if isLoadingMoreHistory { invalidatePendingHistoryLoads() }

            let entries = [entry] + transcriptHistory.filter { $0.id != entry.id }
            transcriptHistory = historyLoader.browser == nil ? entries : Array(entries.prefix(TranscriptHistoryLoader.pageSize))
            if activeHistoryLoadCount > 0 {
                unconfirmedFinalEntries[entry.id] = entry
            }
            if historyLoader.browser != nil && currentHistoryRetentionPolicy() != .forever {
                requestHistoryReload()
            }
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
        guard historyLoader.browser != nil else {
            copyEntries(transcriptHistory)
            return
        }
        Task {
            do {
                copyEntries(try await historyLoader.allEntries())
            } catch {
                appendDiagnostic("Verlauf konnte nicht kopiert werden: \(error.localizedDescription)")
            }
        }
    }

    private func copyEntries(_ entries: [TranscriptHistoryEntry]) {
        let joined =
            entries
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

        Task {
            do {
                try await historyLoader.export(to: url)
                appendDiagnostic("History exportiert")
                appendAudit("history.export")
            } catch {
                appendDiagnostic("History-Export fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    func applyDeletion(_ entryID: UUID) {
        invalidatePendingHistoryLoads()
        if latestHistoryEntry?.id == entryID { latestHistoryEntry = nil }
        unconfirmedFinalEntries.removeValue(forKey: entryID)
        transcriptHistory.removeAll { $0.id == entryID }
        historyDeletionApplied([entryID], transcriptHistory)
        if historyLoader.browser != nil { requestHistoryReload() }
    }

    func removeHistoryEntry(_ entryID: UUID) {
        if historyLoader.browser != nil {
            Task {
                do {
                    try await historyLoader.delete(id: entryID)
                    applyDeletion(entryID)
                } catch {
                    appendDiagnostic("Eintrag konnte nicht gelöscht werden: \(error.localizedDescription)")
                }
            }
            return
        }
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
        latestHistoryEntry = transcriptHistory.first
        historyDeletionApplied([entryID], transcriptHistory)
    }

    func clearHistory() {
        invalidatePendingHistoryLoads()
        guard historyLoader.browser == nil, activeHistoryLoadCount == 0 else {
            let requestedGeneration = historyLoadGeneration
            Task { await clearHistory(requestedGeneration: requestedGeneration) }
            return
        }
        let previousEntries = transcriptHistory
        let remaining = deletingPersistentJobs(for: previousEntries)
        transcriptHistory = remaining
        latestHistoryEntry = remaining.first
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
        guard requestedGeneration == historyLoadGeneration else {
            // Deletion has already committed even if a newer search superseded its UI load.
            reconcileSupersededDeletions(result.deletedEntryIDs)
            result.diagnostics.forEach(appendDiagnostic)
            reportClearResult(remaining: result.entries)
            requestHistoryReload()
            return
        }
        let persistedIDs = Set(result.entries.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter {
            !persistedIDs.contains($0.key) && !result.deletedEntryIDs.contains($0.key)
        }
        transcriptHistory = Self.merging(
            canonicalEntries: result.entries,
            recentEntries: Array(unconfirmedFinalEntries.values)
        )
        latestHistoryEntry = transcriptHistory.first
        let visibleIDs = Set(transcriptHistory.map(\.id))
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { visibleIDs.contains($0.key) }
        historyDeletionApplied(result.deletedEntryIDs, transcriptHistory)
        result.diagnostics.forEach(appendDiagnostic)
        reportClearResult(remaining: result.entries)
        if !historySearchQuery.isEmpty, historyLoader.browser != nil {
            requestHistoryReload()
        }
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

    private func reconcileSupersededDeletions(_ deletedIDs: Set<UUID>) {
        unconfirmedFinalEntries = unconfirmedFinalEntries.filter { !deletedIDs.contains($0.key) }
        transcriptHistory.removeAll { deletedIDs.contains($0.id) }
        if let latestHistoryEntry, deletedIDs.contains(latestHistoryEntry.id) {
            self.latestHistoryEntry = nil
        }
        if !deletedIDs.isEmpty { historyDeletionApplied(deletedIDs, transcriptHistory) }
    }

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
