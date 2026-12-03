import Combine
import Foundation

@MainActor
final class RecoverableDictationsCoordinator: ObservableObject {
    @Published private(set) var recoverableDictations: [RecoverableDictationSummary] = []
    @Published private(set) var recoverableDictationsLoadError: String?
    @Published private(set) var reprocessingDictationID: UUID?

    private let loadRecoverableDictations: () throws -> [RecoverableDictationSummary]
    private let reprocessDictation: (UUID) async throws -> Void
    private let deleteDictation: (UUID) throws -> Void
    private let currentHistory: () -> [TranscriptHistoryEntry]
    private let reloadHistory: () async -> Void
    private let copyHistoryEntry: (TranscriptHistoryEntry) -> Void
    private let appendDiagnostic: (String) -> Void

    init(
        loadRecoverableDictations: @escaping () throws -> [RecoverableDictationSummary],
        reprocessDictation: @escaping (UUID) async throws -> Void,
        deleteDictation: @escaping (UUID) throws -> Void,
        currentHistory: @escaping () -> [TranscriptHistoryEntry],
        reloadHistory: @escaping () async -> Void,
        copyHistoryEntry: @escaping (TranscriptHistoryEntry) -> Void,
        appendDiagnostic: @escaping (String) -> Void
    ) {
        self.loadRecoverableDictations = loadRecoverableDictations
        self.reprocessDictation = reprocessDictation
        self.deleteDictation = deleteDictation
        self.currentHistory = currentHistory
        self.reloadHistory = reloadHistory
        self.copyHistoryEntry = copyHistoryEntry
        self.appendDiagnostic = appendDiagnostic
    }

    func refresh() {
        do {
            recoverableDictations = try loadRecoverableDictations()
            recoverableDictationsLoadError = nil
        } catch {
            recoverableDictationsLoadError = error.localizedDescription
            appendDiagnostic(
                "Wiederherstellbare Diktate konnten nicht geladen werden: \(error.localizedDescription)")
        }
    }

    func reprocess(_ jobID: UUID) {
        guard reprocessingDictationID == nil else { return }
        reprocessingDictationID = jobID
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.reprocessingDictationID = nil }
            do {
                try await self.reprocessDictation(jobID)
                self.refresh()
                await self.reloadHistory()
            } catch is CancellationError {
                self.appendDiagnostic(
                    "Die Wiederverarbeitung wurde unterbrochen und kann erneut gestartet werden.")
                self.refresh()
            } catch {
                self.appendDiagnostic(
                    "Diktat konnte nicht erneut verarbeitet werden: \(error.localizedDescription)")
                self.refresh()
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
        do {
            try deleteDictation(jobID)
            recoverableDictations.removeAll { $0.id == jobID }
        } catch {
            appendDiagnostic("Diktat konnte nicht verworfen werden: \(error.localizedDescription)")
        }
    }

}
