import AudioCore
import Foundation

final class DictationJobPersistenceAdapter: DictationJobPersistenceControlling {
    private let deleteOperation: (UUID) throws -> Void
    private let markInterruptedOperation: () throws -> [UUID]
    private let loadRecoverableOperation: () throws -> [RecoverableDictationSummary]
    private let loadHistoryOperation: () throws -> [TranscriptHistoryEntry]
    private let importHistoryOperation: ([TranscriptHistoryEntry]) throws -> Int
    private let setRetentionPolicyOperation: (AudioRetentionPolicy) -> Void
    private let cleanupPendingDeletionsOperation: () throws -> [UUID]
    private let cleanupOrphanedAudioOperation: () throws -> Int

    init(
        deleteHistoryJob: @escaping (UUID) throws -> Void,
        markOrphanedJobsInterrupted: @escaping () throws -> [UUID],
        loadRecoverableDictations: @escaping () throws -> [RecoverableDictationSummary],
        loadCompletedHistoryEntries: @escaping () throws -> [TranscriptHistoryEntry],
        importLegacyHistoryEntries: @escaping ([TranscriptHistoryEntry]) throws -> Int,
        setAudioRetentionPolicy: @escaping (AudioRetentionPolicy) -> Void,
        cleanupPendingJobDeletions: @escaping () throws -> [UUID],
        cleanupOrphanedAudioArtifacts: @escaping () throws -> Int
    ) {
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

    static func make(storageRootDirectory: URL?) -> DictationRuntimeComposition {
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
        return DictationJobPersistenceAdapter(
            deleteHistoryJob: { id in
                try runtime.deleteHistoryJob(id: id)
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
                runtime.applyAudioRetentionPolicy(policy)
            },
            cleanupPendingJobDeletions: {
                try jobStore.cleanupPendingJobDeletions()
            },
            cleanupOrphanedAudioArtifacts: {
                try runtime.cleanupOrphanedAudioArtifacts()
            })
    }
}
