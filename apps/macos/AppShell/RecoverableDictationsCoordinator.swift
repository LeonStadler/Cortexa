import Foundation

@MainActor
final class RecoverableDictationsCoordinator {
    private let loadRecoverableDictations: () throws -> [RecoverableDictationSummary]
    private let reprocessDictation: (UUID) async throws -> Void
    private let deleteDictation: (UUID) throws -> Void
    private let currentHistory: () -> [TranscriptHistoryEntry]
    private let reloadHistory: () -> Void
    private let copyHistoryEntry: (TranscriptHistoryEntry) -> Void
    private let currentReprocessingID: () -> UUID?
    private let setRecoverableDictations: ([RecoverableDictationSummary]) -> Void
    private let setLoadError: (String?) -> Void
    private let setReprocessingID: (UUID?) -> Void
    private let removeRecoverableDictation: (UUID) -> Void
    private let appendDiagnostic: (String) -> Void

    init(
        loadRecoverableDictations: @escaping () throws -> [RecoverableDictationSummary],
        reprocessDictation: @escaping (UUID) async throws -> Void,
        deleteDictation: @escaping (UUID) throws -> Void,
        currentHistory: @escaping () -> [TranscriptHistoryEntry],
        reloadHistory: @escaping () -> Void,
        copyHistoryEntry: @escaping (TranscriptHistoryEntry) -> Void,
        currentReprocessingID: @escaping () -> UUID?,
        setRecoverableDictations: @escaping ([RecoverableDictationSummary]) -> Void,
        setLoadError: @escaping (String?) -> Void,
        setReprocessingID: @escaping (UUID?) -> Void,
        removeRecoverableDictation: @escaping (UUID) -> Void,
        appendDiagnostic: @escaping (String) -> Void
    ) {
        self.loadRecoverableDictations = loadRecoverableDictations
        self.reprocessDictation = reprocessDictation
        self.deleteDictation = deleteDictation
        self.currentHistory = currentHistory
        self.reloadHistory = reloadHistory
        self.copyHistoryEntry = copyHistoryEntry
        self.currentReprocessingID = currentReprocessingID
        self.setRecoverableDictations = setRecoverableDictations
        self.setLoadError = setLoadError
        self.setReprocessingID = setReprocessingID
        self.removeRecoverableDictation = removeRecoverableDictation
        self.appendDiagnostic = appendDiagnostic
    }

    func refresh() {
        do {
            setRecoverableDictations(try loadRecoverableDictations())
            setLoadError(nil)
        } catch {
            setLoadError(error.localizedDescription)
            appendDiagnostic(
                "Wiederherstellbare Diktate konnten nicht geladen werden: \(error.localizedDescription)")
        }
    }

    func reprocess(_ jobID: UUID) {
        guard currentReprocessingID() == nil else { return }
        setReprocessingID(jobID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setReprocessingID(nil) }
            do {
                try await self.reprocessDictation(jobID)
                self.refresh()
                self.reloadHistory()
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
            removeRecoverableDictation(jobID)
        } catch {
            appendDiagnostic("Diktat konnte nicht verworfen werden: \(error.localizedDescription)")
        }
    }

}
