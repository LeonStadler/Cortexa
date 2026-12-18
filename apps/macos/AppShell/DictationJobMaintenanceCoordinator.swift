import Foundation
import JobPersistence

final class DictationJobMaintenanceCoordinator: Sendable {
    private let store: any DictationJobMaintenanceStoring
    private let reserveAudioCleanup: @Sendable () -> Bool
    private let releaseAudioCleanup: @Sendable () -> Void
    private let reserveDeletion: @Sendable (UUID) -> Bool
    private let releaseDeletion: @Sendable (UUID) -> Void
    private let publishDiagnostic: @Sendable (String) -> Void

    init(
        store: any DictationJobMaintenanceStoring,
        reserveAudioCleanup: @escaping @Sendable () -> Bool,
        releaseAudioCleanup: @escaping @Sendable () -> Void,
        reserveDeletion: @escaping @Sendable (UUID) -> Bool,
        releaseDeletion: @escaping @Sendable (UUID) -> Void,
        publishDiagnostic: @escaping @Sendable (String) -> Void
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
