import Foundation

enum AppStartupMaintenanceEvent: Equatable {
    case pendingDeletionsCompleted(count: Int)
    case pendingDeletionCleanupFailed(String)
    case orphanedAudioRemoved(count: Int)
    case orphanedAudioCleanupFailed(String)
    case orphanedJobsInterrupted(count: Int)
    case orphanedJobsCheckFailed(String)
}

struct AppStartupMaintenanceReport: Equatable {
    let events: [AppStartupMaintenanceEvent]
}

struct AppStartupMaintenanceOperations {
    let cleanupPendingDeletions: () throws -> [UUID]
    let cleanupOrphanedAudio: () throws -> Int
    let setAudioRetentionPolicy: (AudioRetentionPolicy) -> Void
    let markOrphanedJobsInterrupted: () throws -> [UUID]

    init(runtime: DictationRuntimeControlling) {
        cleanupPendingDeletions = { try runtime.cleanupPendingJobDeletions() }
        cleanupOrphanedAudio = { try runtime.cleanupOrphanedAudioArtifacts() }
        setAudioRetentionPolicy = { runtime.setAudioRetentionPolicy($0) }
        markOrphanedJobsInterrupted = { try runtime.markOrphanedJobsInterrupted() }
    }

    init(
        cleanupPendingDeletions: @escaping () throws -> [UUID],
        cleanupOrphanedAudio: @escaping () throws -> Int,
        setAudioRetentionPolicy: @escaping (AudioRetentionPolicy) -> Void,
        markOrphanedJobsInterrupted: @escaping () throws -> [UUID]
    ) {
        self.cleanupPendingDeletions = cleanupPendingDeletions
        self.cleanupOrphanedAudio = cleanupOrphanedAudio
        self.setAudioRetentionPolicy = setAudioRetentionPolicy
        self.markOrphanedJobsInterrupted = markOrphanedJobsInterrupted
    }
}

struct AppStartupMaintenanceCoordinator {
    private let operations: AppStartupMaintenanceOperations

    init(operations: AppStartupMaintenanceOperations) {
        self.operations = operations
    }

    func perform(audioRetentionPolicy: AudioRetentionPolicy) -> AppStartupMaintenanceReport {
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
