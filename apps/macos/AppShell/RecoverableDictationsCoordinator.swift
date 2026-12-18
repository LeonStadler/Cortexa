import Combine
import Foundation

private actor RecoverableDictationsLoader {
    private let loadOperation: @Sendable () throws -> [RecoverableDictationSummary]

    init(loadOperation: @escaping @Sendable () throws -> [RecoverableDictationSummary]) {
        self.loadOperation = loadOperation
    }

    func page(browser: any HistoryBrowsing, offset: Int) throws -> [RecoverableDictationSummary] {
        try browser.recoveryPage(limit: TranscriptHistoryLoader.pageSize + 1, offset: offset)
    }

    func load() throws -> [RecoverableDictationSummary] {
        try loadOperation()
    }
}

@MainActor
final class RecoverableDictationsCoordinator: ObservableObject {
    @Published private(set) var recoverableDictations: [RecoverableDictationSummary] = []
    @Published private(set) var recoverableDictationsLoadError: String?
    @Published private(set) var reprocessingDictationID: UUID?

    private let recoverableDictationsLoader: RecoverableDictationsLoader
    private let reprocessDictation: @MainActor @Sendable (UUID) async throws -> Void
    private let deleteDictation: (UUID) throws -> Void
    private let currentHistory: () -> [TranscriptHistoryEntry]
    private let reloadHistory: () async -> Void
    private let copyHistoryEntry: (TranscriptHistoryEntry) -> Void
    private let appendDiagnostic: (String) -> Void
    private var recoveryLoadGeneration: UInt64 = 0

    init(
        loadRecoverableDictations: @escaping @Sendable () throws -> [RecoverableDictationSummary],
        reprocessDictation: @escaping @MainActor @Sendable (UUID) async throws -> Void,
        deleteDictation: @escaping (UUID) throws -> Void,
        currentHistory: @escaping () -> [TranscriptHistoryEntry],
        reloadHistory: @escaping () async -> Void,
        copyHistoryEntry: @escaping (TranscriptHistoryEntry) -> Void,
        appendDiagnostic: @escaping (String) -> Void
    ) {
        self.recoverableDictationsLoader = RecoverableDictationsLoader(loadOperation: loadRecoverableDictations)
        self.reprocessDictation = reprocessDictation
        self.deleteDictation = deleteDictation
        self.currentHistory = currentHistory
        self.reloadHistory = reloadHistory
        self.copyHistoryEntry = copyHistoryEntry
        self.appendDiagnostic = appendDiagnostic
    }

    @Published private(set) var hasMore = false
    private var recoveryOffset = 0

    func nextPage(browser: any HistoryBrowsing) async {
        recoveryLoadGeneration &+= 1
        let generation = recoveryLoadGeneration
        do {
            let entries = try await recoverableDictationsLoader.page(browser: browser, offset: recoveryOffset)
            guard generation == recoveryLoadGeneration else { return }
            hasMore = entries.count > TranscriptHistoryLoader.pageSize
            let seen = Set(recoverableDictations.map(\.id))
            recoverableDictations += entries.prefix(TranscriptHistoryLoader.pageSize).filter { !seen.contains($0.id) }
            recoveryOffset += TranscriptHistoryLoader.pageSize
        } catch {
            guard generation == recoveryLoadGeneration else { return }
            recoverableDictationsLoadError = error.localizedDescription
        }
    }

    func refresh() async {
        recoveryLoadGeneration &+= 1
        let requestedGeneration = recoveryLoadGeneration
        do {
            let entries = try await recoverableDictationsLoader.load()
            guard requestedGeneration == recoveryLoadGeneration else { return }
            hasMore = entries.count > TranscriptHistoryLoader.pageSize
            recoveryOffset = TranscriptHistoryLoader.pageSize
            recoverableDictations = Array(entries.prefix(TranscriptHistoryLoader.pageSize))
            recoverableDictationsLoadError = nil
        } catch {
            guard requestedGeneration == recoveryLoadGeneration else { return }
            recoverableDictationsLoadError = error.localizedDescription
            appendDiagnostic(
                "Wiederherstellbare Diktate konnten nicht geladen werden: \(error.localizedDescription)")
        }
    }

    func applyDeletion(_ ids: Set<UUID>) {
        recoveryLoadGeneration &+= 1
        recoverableDictations.removeAll { ids.contains($0.id) }
    }

    func reprocess(_ jobID: UUID) {
        perform(jobID, operation: reprocessDictation)
    }

    func perform(_ jobID: UUID, operation: @escaping @MainActor @Sendable (UUID) async throws -> Void) {
        guard !AppUninstaller.isBusy, reprocessingDictationID == nil else { return }
        recoveryLoadGeneration &+= 1
        reprocessingDictationID = jobID
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.reprocessingDictationID = nil }
            do {
                try await operation(jobID)
                await self.refresh()
                await self.reloadHistory()
            } catch is CancellationError {
                self.appendDiagnostic(
                    "Die Wiederverarbeitung wurde unterbrochen und kann erneut gestartet werden.")
                await self.refresh()
            } catch {
                self.appendDiagnostic(
                    "Diktat konnte nicht erneut verarbeitet werden: \(error.localizedDescription)")
                await self.refresh()
            }
        }
    }

    func copyTranscript(_ jobID: UUID) {
        guard let entry = currentHistory().first(where: { $0.id == jobID }) else {
            appendDiagnostic("Gesichertes Transkript für Diktat \(jobID.uuidString) ist nicht verfügbar.")
            return
        }
        copyHistoryEntry(entry)
    }

    func discard(_ jobID: UUID) {
        recoveryLoadGeneration &+= 1
        do {
            try deleteDictation(jobID)
            recoverableDictations.removeAll { $0.id == jobID }
        } catch {
            appendDiagnostic("Diktat konnte nicht verworfen werden: \(error.localizedDescription)")
        }
    }

}
