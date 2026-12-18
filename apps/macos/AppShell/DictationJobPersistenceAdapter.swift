import AudioCore
import Foundation

final class DictationJobPersistenceAdapter: DictationJobPersistenceControlling {
    let historyBrowser: (any HistoryBrowsing)?
    private let deleteOperation: @Sendable (UUID) throws -> Void
    private let markInterruptedOperation: @Sendable () throws -> [UUID]
    private let loadRecoverableOperation: @Sendable () throws -> [RecoverableDictationSummary]
    private let loadHistoryOperation: @Sendable () throws -> [TranscriptHistoryEntry]
    private let importHistoryOperation: @Sendable ([TranscriptHistoryEntry]) throws -> Int
    private let setRetentionPolicyOperation: @Sendable (AudioRetentionPolicy) -> Void
    private let cleanupPendingDeletionsOperation: @Sendable () throws -> [UUID]
    private let cleanupOrphanedAudioOperation: @Sendable () throws -> Int

    init(
        historyBrowser: (any HistoryBrowsing)?,
        deleteHistoryJob: @escaping @Sendable (UUID) throws -> Void,
        markOrphanedJobsInterrupted: @escaping @Sendable () throws -> [UUID],
        loadRecoverableDictations: @escaping @Sendable () throws -> [RecoverableDictationSummary],
        loadCompletedHistoryEntries: @escaping @Sendable () throws -> [TranscriptHistoryEntry],
        importLegacyHistoryEntries: @escaping @Sendable ([TranscriptHistoryEntry]) throws -> Int,
        setAudioRetentionPolicy: @escaping @Sendable (AudioRetentionPolicy) -> Void,
        cleanupPendingJobDeletions: @escaping @Sendable () throws -> [UUID],
        cleanupOrphanedAudioArtifacts: @escaping @Sendable () throws -> Int
    ) {
        self.historyBrowser = historyBrowser
        self.deleteOperation = deleteHistoryJob
        self.markInterruptedOperation = markOrphanedJobsInterrupted
        self.loadRecoverableOperation = loadRecoverableDictations
        self.loadHistoryOperation = loadCompletedHistoryEntries
        self.importHistoryOperation = importLegacyHistoryEntries
        self.setRetentionPolicyOperation = setAudioRetentionPolicy
        self.cleanupPendingDeletionsOperation = cleanupPendingJobDeletions
        self.cleanupOrphanedAudioOperation = cleanupOrphanedAudioArtifacts
    }

    func deleteHistoryJob(id: UUID) throws {
        try deleteOperation(id)
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] {
        try markInterruptedOperation()
    }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        try loadRecoverableOperation()
    }

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] {
        try loadHistoryOperation()
    }

    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int {
        try importHistoryOperation(entries)
    }

    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        setRetentionPolicyOperation(policy)
    }

    func cleanupPendingJobDeletions() throws -> [UUID] {
        try cleanupPendingDeletionsOperation()
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        try cleanupOrphanedAudioOperation()
    }
}

struct DictationRuntimeComposition {
    let runtime: DictationRuntimeControlling
    let jobs: DictationJobPersistenceControlling
    let reprocessor: DictationReprocessingControlling
}

struct DictationRuntimeInfrastructure {
    let audioProcessingQueue: AudioProcessingQueue
    let maintenanceStore: any DictationJobMaintenanceStoring
    let durableJobCoordinator: DurableDictationJobCoordinator
    let audioJournalArtifactStore: any AudioJournalArtifactAccessing
}

enum DictationRuntimeFactory {
    static func makeInfrastructure(storageRootDirectory: URL?) -> DictationRuntimeInfrastructure {
        let audioProcessingQueue = AudioProcessingQueue(
            label: "cortexa.dictation.audio-processing",
            qos: .userInitiated)
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: storageRootDirectory))
        let audioJournalArtifactStore = AudioJournalArtifactStore(
            directoryURL: AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: storageRootDirectory))
        let historyFileURL = AppShellStoragePaths.historyStorageURL(rootDirectory: storageRootDirectory)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioJournalArtifactStore,
            historyFileURL: historyFileURL)
        let durableJobCoordinator = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioJournalArtifactStore,
            audioProcessingQueue: audioProcessingQueue)
        return DictationRuntimeInfrastructure(
            audioProcessingQueue: audioProcessingQueue,
            maintenanceStore: maintenanceStore,
            durableJobCoordinator: durableJobCoordinator,
            audioJournalArtifactStore: audioJournalArtifactStore)
    }

    @MainActor static func make(storageRootDirectory: URL?) -> DictationRuntimeComposition {
        let infrastructure = makeInfrastructure(storageRootDirectory: storageRootDirectory)
        let runtime = DictationRuntime(
            audioProcessingQueue: infrastructure.audioProcessingQueue,
            sessionJobStore: infrastructure.durableJobCoordinator,
            audioJournalStore: infrastructure.durableJobCoordinator,
            jobMaintenanceStore: infrastructure.maintenanceStore,
            reprocessingJobStore: infrastructure.durableJobCoordinator,
            audioJournalArtifactAccess: infrastructure.audioJournalArtifactStore,
            finalizationJobAccess: infrastructure.durableJobCoordinator,
            reprocessingOperation: nil,
            microphonePermissionOperation: nil,
            adapters: .live())
        return DictationRuntimeComposition(
            runtime: runtime,
            jobs: makeJobPersistenceAdapter(runtime: runtime),
            reprocessor: runtime.makeReprocessingController())
    }

    static func makeJobPersistenceAdapter(runtime: DictationRuntime) -> DictationJobPersistenceAdapter {
        let jobStore = runtime.jobMaintenanceStore
        let jobOperations = runtime.jobOperationCoordinator
        let maintenanceCoordinator = DictationJobMaintenanceCoordinator(
            store: jobStore,
            reserveAudioCleanup: { jobOperations.reserveAudioCleanup() },
            releaseAudioCleanup: { jobOperations.releaseAudioCleanup() },
            reserveDeletion: { id in jobOperations.reserveDeletion(jobID: id) },
            releaseDeletion: { id in jobOperations.releaseDeletion(jobID: id) },
            publishDiagnostic: { [weak runtime] message in runtime?.reportJobMaintenanceDiagnostic(message) })
        return DictationJobPersistenceAdapter(
            historyBrowser: jobStore as? any HistoryBrowsing,
            deleteHistoryJob: { id in
                try maintenanceCoordinator.deleteHistoryJob(id: id)
            },
            markOrphanedJobsInterrupted: {
                try jobStore.markOrphanedJobsInterrupted()
            },
            loadRecoverableDictations: {
                try jobStore.loadRecoverableDictations()
            },
            loadCompletedHistoryEntries: {
                try jobStore.loadCompletedHistoryEntries()
            },
            importLegacyHistoryEntries: { entries in
                try jobStore.importLegacyHistoryEntries(entries)
            },
            setAudioRetentionPolicy: { policy in
                maintenanceCoordinator.applyAudioRetentionPolicy(policy)
            },
            cleanupPendingJobDeletions: {
                try jobStore.cleanupPendingJobDeletions()
            },
            cleanupOrphanedAudioArtifacts: {
                try maintenanceCoordinator.cleanupOrphanedAudioArtifacts()
            })
    }
}
