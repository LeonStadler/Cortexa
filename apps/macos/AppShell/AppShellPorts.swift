import AIProcessingCore
import Foundation

struct SpeechModelRemovalLease: Equatable, Sendable {
    let modelID: String
    let token: UUID
}

protocol DictationJobPersistenceControlling: AnyObject {
    func deleteHistoryJob(id: UUID) throws
    func markOrphanedJobsInterrupted() throws -> [UUID]
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary]
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry]
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy)
    func cleanupPendingJobDeletions() throws -> [UUID]
    func cleanupOrphanedAudioArtifacts() throws -> Int
}

protocol DictationReprocessingControlling: AnyObject {
    func reprocessDictation(jobID: UUID) async throws
}

protocol DictationRuntimeControlling: AnyObject {
    var hasActiveCommandSession: Bool { get }
    var onStatus: ((DictationRuntimeStatus) -> Void)? { get set }
    var onDiagnostic: ((String) -> Void)? { get set }
    var onDebugEvent: ((String) -> Void)? { get set }
    var onTranscript: ((String) -> Void)? { get set }
    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)? { get set }
    var onSessionActivityChanged: ((Bool) -> Void)? { get set }
    var onPermissionInteractionFinished: (() -> Void)? { get set }

    func beginModelRemoval(modelID: String) throws -> SpeechModelRemovalLease
    func endModelRemoval(_ lease: SpeechModelRemovalLease)
    func prepareRuntime()
    func prepareRuntimeIfModelAvailable()
    func setVoiceModelActiveDuration(_ duration: VoiceModelActiveDuration)
    func toggle(options: DictationStartOptions) async
    func cancel() async
    func finishDictationAndPrepareForTermination() async
    func saveDictationAndPrepareForTermination() async
    func start(options: DictationStartOptions) async
    func openMicrophoneSettings()
    func openAccessibilitySettings()
    func promptAccessibilityTrustFromUser()
    func setAIProcessingService(_ service: AIProcessingService)
}

extension DictationRuntimeControlling {
    var hasActiveCommandSession: Bool { false }
}

protocol GlobalHotkeyRegistering: AnyObject {
    var onToggle: (() -> Void)? { get set }
    var onHoldPress: (() -> Void)? { get set }
    var onHoldRelease: (() -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }
    var onModeSwitch: (() -> Void)? { get set }

    @discardableResult
    func register(
        shortcut: HotkeyBinding,
        shortcutEnabled: Bool,
        holdShortcut: HotkeyBinding?,
        holdEnabled: Bool,
        cancelShortcut: HotkeyBinding?,
        cancelEnabled: Bool,
        modeShortcut: HotkeyBinding?,
        modeEnabled: Bool,
        force: Bool
    ) -> Bool
}

protocol AIRemoteProviderSecretStoring: AnyObject, AIRemoteProviderCredentialProviding {
    func saveAPIKey(_ key: String, providerID: String) throws
    func removeAPIKey(providerID: String)
}
