import Foundation
import JobPersistence

final class DictationJobMaintenanceCoordinator {
    private let store: any DictationJobMaintenanceStoring
    private let reserveAudioCleanup: () -> Bool
    private let releaseAudioCleanup: () -> Void
    private let reserveDeletion: (UUID) -> Bool
    private let releaseDeletion: (UUID) -> Void
    private let publishDiagnostic: (String) -> Void

    init(
        store: any DictationJobMaintenanceStoring,
        reserveAudioCleanup: @escaping () -> Bool,
        releaseAudioCleanup: @escaping () -> Void,
        reserveDeletion: @escaping (UUID) -> Bool,
        releaseDeletion: @escaping (UUID) -> Void,
        publishDiagnostic: @escaping (String) -> Void
    ) {
        self.store = store
        self.reserveAudioCleanup = reserveAudioCleanup
        self.releaseAudioCleanup = releaseAudioCleanup
        self.reserveDeletion = reserveDeletion
        self.releaseDeletion = releaseDeletion
        self.publishDiagnostic = publishDiagnostic
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        guard reserveAudioCleanup() else {
            throw JobPersistenceError.invalidData(
                "Audioartefakte können während eines aktiven Diktats nicht bereinigt werden.")
        }
        defer { releaseAudioCleanup() }
        return try store.cleanupOrphanedAudioArtifacts()
    }

    func deleteHistoryJob(id: UUID) throws {
        guard reserveDeletion(id) else {
            throw JobPersistenceError.invalidData(
                "Das Diktat wird gerade verarbeitet oder gelöscht und kann deshalb nicht gelöscht werden.")
        }
        defer { releaseDeletion(id) }
        try store.deleteHistoryJob(id: id)
    }

    func applyAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        store.setAudioRetentionPolicy(policy)
        Task { [weak self] in
            guard let self else { return }
            do {
                try self.cleanupCompletedAudioJournals(policy: policy, now: Date())
            } catch {
                self.publishDiagnostic(error.localizedDescription)
            }
        }
    }

    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws {
        try store.cleanupCompletedAudioJournals(policy: policy, now: now)
    }
}
