import Foundation
import JobPersistence

struct RetentionImpact: Sendable {
    let expiredJobs: Set<UUID>
    let additionalAudioCount: Int
}

protocol HistoryBrowsing: Sendable {
    func historyPage(limit: Int, offset: Int, search: String) throws -> [TranscriptHistoryEntry]
    func recoveryPage(limit: Int, offset: Int) throws -> [RecoverableDictationSummary]
    func revisions(jobID: UUID) throws -> [DictationResultRevision]
    func activate(jobID: UUID, revisionID: UUID) throws
    func retentionImpact(history: HistoryRetentionPolicy, audio: AudioRetentionPolicy, now: Date) throws -> RetentionImpact
}

struct TranscriptHistoryLoadResult: Sendable {
    let entries: [TranscriptHistoryEntry]
    let diagnostics: [String]
    let deletedEntryIDs: Set<UUID>
}

private enum TranscriptHistoryMigrationError: Error, LocalizedError {
    case incompleteImport(Int)

    var errorDescription: String? {
        switch self {
        case let .incompleteImport(count):
            return "Die alte History kann nicht entfernt werden: Für \(count) Einträge fehlt noch ein bestätigter SQLite-Datensatz."
        }
    }
}

/// Serializes legacy import, verification, retirement and retention work away from the UI actor.
actor TranscriptHistoryLoader {
    static let pageSize = 50
    nonisolated let browser: (any HistoryBrowsing)?
    private let historyStore: any TranscriptHistoryStoring
    private let loadPersistentHistory: @Sendable () throws -> [TranscriptHistoryEntry]
    private let importLegacyHistory: @Sendable ([TranscriptHistoryEntry]) throws -> Int
    private let deletePersistentJob: @Sendable (UUID) throws -> Void
    private let retireLegacyHistory: @Sendable () throws -> Void

    init(
        browser: (any HistoryBrowsing)?,
        historyStore: any TranscriptHistoryStoring,
        loadPersistentHistory: @escaping @Sendable () throws -> [TranscriptHistoryEntry],
        importLegacyHistory: @escaping @Sendable ([TranscriptHistoryEntry]) throws -> Int,
        deletePersistentJob: @escaping @Sendable (UUID) throws -> Void,
        retireLegacyHistory: @escaping @Sendable () throws -> Void
    ) {
        self.browser = browser
        self.historyStore = historyStore
        self.loadPersistentHistory = loadPersistentHistory
        self.importLegacyHistory = importLegacyHistory
        self.deletePersistentJob = deletePersistentJob
        self.retireLegacyHistory = retireLegacyHistory
    }

    func page(offset: Int, search: String) throws -> [TranscriptHistoryEntry] {
        guard let browser else { return try loadPersistentHistory() }
        return try browser.historyPage(limit: Self.pageSize + 1, offset: offset, search: search)
    }

    func allEntries() throws -> [TranscriptHistoryEntry] {
        try loadPersistentHistory()
    }

    func delete(id: UUID) throws {
        try deletePersistentJob(id)
    }

    func export(to url: URL) throws {
        try historyStore.exportText(entries: loadPersistentHistory(), to: url)
    }

    func revisions(jobID: UUID) throws -> [DictationResultRevision] {
        guard let browser else { throw JobPersistenceError.invalidData("Verlauf nicht verfügbar.") }
        return try browser.revisions(jobID: jobID)
    }

    func activate(jobID: UUID, revisionID: UUID) throws {
        guard let browser else { throw JobPersistenceError.invalidData("Verlauf nicht verfügbar.") }
        try browser.activate(jobID: jobID, revisionID: revisionID)
    }

    func retentionImpact(history: HistoryRetentionPolicy, audio: AudioRetentionPolicy) throws -> RetentionImpact {
        guard let browser else { throw JobPersistenceError.invalidData("Verlauf nicht verfügbar.") }
        return try browser.retentionImpact(history: history, audio: audio, now: Date())
    }

    func load(retentionPolicy: HistoryRetentionPolicy, now: Date) -> TranscriptHistoryLoadResult {
        load(retentionPolicy: retentionPolicy, now: now, limit: Self.pageSize)
    }

    private func load(retentionPolicy: HistoryRetentionPolicy, now: Date, limit: Int) -> TranscriptHistoryLoadResult {
        var diagnostics: [String] = []
        var retainedLegacyEntries: [TranscriptHistoryEntry]?

        do {
            let savedEntries = try historyStore.load()
            retainedLegacyEntries = savedEntries
            let importedCount = try importLegacyHistory(savedEntries)
            let persistentEntries = try savedEntries.isEmpty && browser != nil ? [] : loadPersistentHistory()
            let persistentIDs = Set(persistentEntries.map(\.id))
            let missingLegacyIDs = savedEntries
                .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.id)
                .filter { !persistentIDs.contains($0) }
            guard missingLegacyIDs.isEmpty else {
                throw TranscriptHistoryMigrationError.incompleteImport(missingLegacyIDs.count)
            }

            try retireLegacyHistory()
            if let browser {
                var deleted = Set<UUID>()
                if retentionPolicy != .forever {
                    let impact = try browser.retentionImpact(history: retentionPolicy, audio: .forever, now: now)
                    for id in impact.expiredJobs {
                        do {
                            try deletePersistentJob(id)
                            deleted.insert(id)
                        } catch {
                            diagnostics.append("Diktat \(id) konnte nicht gelöscht werden: \(error.localizedDescription)")
                        }
                    }
                }
                let page = try browser.historyPage(limit: limit, offset: 0, search: "")
                if importedCount > 0 { diagnostics.append("\(importedCount) Einträge dauerhaft übernommen.") }
                diagnostics.append("History geladen: \(page.count)")
                return TranscriptHistoryLoadResult(entries: page, diagnostics: diagnostics, deletedEntryIDs: deleted)
            }
            let savedIDs = Set(savedEntries.map(\.id))
            let recoveredEntries = persistentEntries.filter { !savedIDs.contains($0.id) }
            let sortedEntries = Self.sortedNewestFirst(persistentEntries)
            var deletedEntryIDs: Set<UUID> = []
            let retainedEntries = applyingRetention(
                to: sortedEntries,
                policy: retentionPolicy,
                now: now,
                diagnostics: &diagnostics,
                deletedEntryIDs: &deletedEntryIDs
            )

            if importedCount > 0 {
                diagnostics.append("\(importedCount) Einträge aus der bisherigen History dauerhaft übernommen.")
            }
            if !recoveredEntries.isEmpty {
                diagnostics.append("\(recoveredEntries.count) abgeschlossene Diktate aus dem Job-Speicher wiederhergestellt.")
            }
            diagnostics.append("History geladen: \(retainedEntries.count)")
            return TranscriptHistoryLoadResult(
                entries: retainedEntries,
                diagnostics: diagnostics,
                deletedEntryIDs: deletedEntryIDs
            )
        } catch {
            diagnostics.append("History-Load fehlgeschlagen: \(error.localizedDescription)")
            let legacyEntries = retainedLegacyEntries ?? []
            do {
                let persistentEntries = try loadPersistentHistory()
                let persistentIDs = Set(persistentEntries.map(\.id))
                let visibleEntries = persistentEntries + legacyEntries.filter { !persistentIDs.contains($0.id) }
                let sortedEntries = Self.sortedNewestFirst(visibleEntries)
                if !legacyEntries.isEmpty && !persistentEntries.isEmpty {
                    diagnostics.append("Alte und gespeicherte History werden gemeinsam angezeigt. Bei gleicher ID bleibt die gespeicherte Version in SQLite erhalten; der Abgleich ist offen.")
                }
                return TranscriptHistoryLoadResult(
                    entries: sortedEntries,
                    diagnostics: diagnostics,
                    deletedEntryIDs: []
                )
            } catch {
                diagnostics.append("Gespeicherte History konnte ebenfalls nicht geladen werden: \(error.localizedDescription)")
                return TranscriptHistoryLoadResult(
                    entries: legacyEntries,
                    diagnostics: diagnostics,
                    deletedEntryIDs: []
                )
            }
        }
    }

    func clear(now: Date) -> TranscriptHistoryLoadResult {
        let loaded = load(retentionPolicy: .forever, now: now, limit: -1)
        var diagnostics = loaded.diagnostics
        var deletedEntryIDs = loaded.deletedEntryIDs
        var failedEntries: [TranscriptHistoryEntry] = []

        for entry in loaded.entries {
            do {
                try deletePersistentJob(entry.id)
                deletedEntryIDs.insert(entry.id)
            } catch {
                failedEntries.append(entry)
                diagnostics.append(
                    "History-Eintrag \(entry.id.uuidString) konnte nicht gelöscht werden: \(error.localizedDescription)"
                )
            }
        }

        return TranscriptHistoryLoadResult(
            entries: failedEntries,
            diagnostics: diagnostics,
            deletedEntryIDs: deletedEntryIDs
        )
    }

    private func applyingRetention(
        to entries: [TranscriptHistoryEntry],
        policy: HistoryRetentionPolicy,
        now: Date,
        diagnostics: inout [String],
        deletedEntryIDs: inout Set<UUID>
    ) -> [TranscriptHistoryEntry] {
        let retentionEligible: [TranscriptHistoryEntry]
        if let retainedDays = policy.retainedDays {
            let cutoff = Calendar.current.date(byAdding: .day, value: -retainedDays, to: now) ?? .distantPast
            retentionEligible = entries.filter { $0.createdAt >= cutoff }
        } else {
            retentionEligible = entries
        }

        let selectedIDs = Set(retentionEligible.map(\.id))
        let kept = entries.filter { selectedIDs.contains($0.id) }
        let candidates = entries.filter { !selectedIDs.contains($0.id) }
        guard !candidates.isEmpty else { return kept }

        var failed: [TranscriptHistoryEntry] = []
        for entry in candidates {
            do {
                try deletePersistentJob(entry.id)
                deletedEntryIDs.insert(entry.id)
            } catch {
                failed.append(entry)
                diagnostics.append("Verknüpfter Diktatjob \(entry.id.uuidString) konnte nicht gelöscht werden: \(error.localizedDescription)")
            }
        }
        let remaining = kept + failed
        diagnostics.append(
            "History bereinigt: \(remaining.count) Einträge verbleiben; fehlgeschlagene Löschungen bleiben erhalten."
        )
        return remaining
    }

    private static func sortedNewestFirst(_ entries: [TranscriptHistoryEntry]) -> [TranscriptHistoryEntry] {
        entries.sorted {
            if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.createdAt > $1.createdAt
        }
    }
}
