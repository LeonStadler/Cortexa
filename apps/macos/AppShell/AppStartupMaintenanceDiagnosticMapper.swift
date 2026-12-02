enum AppStartupMaintenanceDiagnosticMapper {
    static func message(for event: AppStartupMaintenanceEvent) -> String {
        switch event {
        case .pendingDeletionsCompleted(let count):
            "\(count) ausstehende Diktatlöschungen wurden beim Start abgeschlossen."
        case .pendingDeletionCleanupFailed(let message):
            message
        case .orphanedAudioRemoved(let count):
            "\(count) verwaiste Audioartefakte wurden beim Start entfernt."
        case .orphanedAudioCleanupFailed(let message):
            "Verwaiste Audioartefakte konnten nicht bereinigt werden: \(message)"
        case .orphanedJobsInterrupted(let count):
            "\(count) unterbrochene Diktate sind für eine manuelle Wiederaufnahme gesichert."
        case .orphanedJobsCheckFailed(let message):
            "Unterbrochene Diktate konnten nicht geprüft werden: \(message)"
        }
    }
}
