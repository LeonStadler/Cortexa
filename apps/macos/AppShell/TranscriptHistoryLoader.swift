import Foundation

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
    private let historyStore: any TranscriptHistoryStoring
    private let loadPersistentHistory: @Sendable () throws -> [TranscriptHistoryEntry]
    private let importLegacyHistory: @Sendable ([TranscriptHistoryEntry]) throws -> Int
    private let deletePersistentJob: @Sendable (UUID) throws -> Void
    private let retireLegacyHistory: @Sendable () throws -> Void

    init(
        historyStore: any TranscriptHistoryStoring,
        loadPersistentHistory: @escaping @Sendable () throws -> [TranscriptHistoryEntry],
        importLegacyHistory: @escaping @Sendable ([TranscriptHistoryEntry]) throws -> Int,
        deletePersistentJob: @escaping @Sendable (UUID) throws -> Void,
        retireLegacyHistory: @escaping @Sendable () throws -> Void
    ) {
        self.historyStore = historyStore
        self.loadPersistentHistory = loadPersistentHistory
        self.importLegacyHistory = importLegacyHistory
        self.deletePersistentJob = deletePersistentJob
        self.retireLegacyHistory = retireLegacyHistory
    }

    func load(retentionPolicy: HistoryRetentionPolicy, now: Date) -> TranscriptHistoryLoadResult {
        var diagnostics: [String] = []
        var retainedLegacyEntries: [TranscriptHistoryEntry]?

        do {
            let savedEntries = try historyStore.load()
            retainedLegacyEntries = savedEntries
            let importedCount = try importLegacyHistory(savedEntries)
            let persistentEntries = try loadPersistentHistory()
            let persistentIDs = Set(persistentEntries.map(\.id))
            let missingLegacyIDs = savedEntries
                .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.id)
                .filter { !persistentIDs.contains($0) }
            guard missingLegacyIDs.isEmpty else {
                throw TranscriptHistoryMigrationError.incompleteImport(missingLegacyIDs.count)
            }

            try retireLegacyHistory()
            let savedIDs = Set(savedEntries.map(\.id))
            let recoveredEntries = persistentEntries.filter { !savedIDs.contains($0.id) }
            let sortedEntries = Self.sortedNewestFirst(persistentEntries)
            var deletedEntryIDs: Set<UUID> = []
            let retainedEntries = applyingRetentionAndLimit(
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
        let loaded = load(retentionPolicy: .forever, now: now)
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

    private func applyingRetentionAndLimit(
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

        let selectedIDs = Set(retentionEligible.prefix(500).map(\.id))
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
