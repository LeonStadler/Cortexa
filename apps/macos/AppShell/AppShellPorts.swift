import AIProcessingCore
import Foundation

struct SpeechModelRemovalLease: Equatable, Sendable {
    let modelID: String
    let token: UUID
}

protocol DictationJobPersistenceControlling: AnyObject, Sendable {
    var historyBrowser: (any HistoryBrowsing)? { get }
    func deleteHistoryJob(id: UUID) throws
    func markOrphanedJobsInterrupted() throws -> [UUID]
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary]
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry]
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy)
    func cleanupPendingJobDeletions() throws -> [UUID]
    func cleanupOrphanedAudioArtifacts() throws -> Int
}

extension DictationJobPersistenceControlling {
    var historyBrowser: (any HistoryBrowsing)? { nil }
}

protocol DictationReprocessingControlling: AnyObject, Sendable {
    @MainActor func reprocessDictation(jobID: UUID) async throws
    @MainActor func reprocessDictation(_ request: ReprocessingRequest) async throws
}

extension DictationReprocessingControlling {
    @MainActor func reprocessDictation(_ request: ReprocessingRequest) async throws {
        guard case .resume = request.intent else { throw CocoaError(.featureUnsupported) }
        try await reprocessDictation(jobID: request.jobID)
    }
}

protocol DictationRuntimeControlling: AnyObject, Sendable {
    func bindFocusedTarget()
    var isSessionRunning: Bool { get }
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
    var isSessionRunning: Bool { false }
}

protocol GlobalHotkeyRegistering: AnyObject {
    var onToggle: (() -> Void)? { get set }
    var onHoldPress: (() -> Void)? { get set }
    var onHoldRelease: (() -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }
    var onModeSwitch: (() -> Void)? { get set }
    var onBindTarget: (() -> Void)? { get set }

    func registerBindTargetShortcut(_ shortcut: HotkeyBinding?) -> Bool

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
