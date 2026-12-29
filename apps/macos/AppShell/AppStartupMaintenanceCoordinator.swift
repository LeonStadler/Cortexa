import Foundation

enum AppStartupMaintenanceEvent: Equatable, Sendable {
    case pendingDeletionsCompleted(count: Int)
    case pendingDeletionCleanupFailed(String)
    case orphanedAudioRemoved(count: Int)
    case orphanedAudioCleanupFailed(String)
    case orphanedJobsInterrupted(count: Int)
    case orphanedJobsCheckFailed(String)
}

struct AppStartupMaintenanceReport: Equatable, Sendable {
    let events: [AppStartupMaintenanceEvent]
}

struct AppStartupMaintenanceOperations: Sendable {
    let cleanupPendingDeletions: @Sendable () throws -> [UUID]
    let cleanupOrphanedAudio: @Sendable () throws -> Int
    let setAudioRetentionPolicy: @Sendable (AudioRetentionPolicy) -> Void
    let markOrphanedJobsInterrupted: @Sendable () throws -> [UUID]

    init(jobs: DictationJobPersistenceControlling) {
        cleanupPendingDeletions = { try jobs.cleanupPendingJobDeletions() }
        cleanupOrphanedAudio = { try jobs.cleanupOrphanedAudioArtifacts() }
        setAudioRetentionPolicy = { jobs.setAudioRetentionPolicy($0) }
        markOrphanedJobsInterrupted = { try jobs.markOrphanedJobsInterrupted() }
    }

    init(
        cleanupPendingDeletions: @escaping @Sendable () throws -> [UUID],
        cleanupOrphanedAudio: @escaping @Sendable () throws -> Int,
        setAudioRetentionPolicy: @escaping @Sendable (AudioRetentionPolicy) -> Void,
        markOrphanedJobsInterrupted: @escaping @Sendable () throws -> [UUID]
    ) {
        self.cleanupPendingDeletions = cleanupPendingDeletions
        self.cleanupOrphanedAudio = cleanupOrphanedAudio
        self.setAudioRetentionPolicy = setAudioRetentionPolicy
        self.markOrphanedJobsInterrupted = markOrphanedJobsInterrupted
    }
}

struct AppStartupMaintenanceCoordinator: Sendable {
    private let operations: AppStartupMaintenanceOperations

    init(operations: AppStartupMaintenanceOperations) {
        self.operations = operations
    }

    func perform(audioRetentionPolicy: AudioRetentionPolicy) async -> AppStartupMaintenanceReport {
        await Task.detached(priority: .utility) {
            self.performSynchronously(audioRetentionPolicy: audioRetentionPolicy)
        }.value
    }

    private func performSynchronously(audioRetentionPolicy: AudioRetentionPolicy) -> AppStartupMaintenanceReport {
        var events: [AppStartupMaintenanceEvent] = []

        do {
            let deletedIDs = try operations.cleanupPendingDeletions()
            if !deletedIDs.isEmpty {
                events.append(.pendingDeletionsCompleted(count: deletedIDs.count))
            }
        } catch {
            events.append(.pendingDeletionCleanupFailed(error.localizedDescription))
        }

        do {
            let removedCount = try operations.cleanupOrphanedAudio()
            if removedCount > 0 {
                events.append(.orphanedAudioRemoved(count: removedCount))
            }
        } catch {
            events.append(.orphanedAudioCleanupFailed(error.localizedDescription))
        }

        operations.setAudioRetentionPolicy(audioRetentionPolicy)

        do {
            let interruptedIDs = try operations.markOrphanedJobsInterrupted()
            if !interruptedIDs.isEmpty {
                events.append(.orphanedJobsInterrupted(count: interruptedIDs.count))
            }
        } catch {
            events.append(.orphanedJobsCheckFailed(error.localizedDescription))
        }

        return AppStartupMaintenanceReport(events: events)
    }
}
