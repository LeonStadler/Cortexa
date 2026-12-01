import AIProcessingCore
import ASRCore
import AVFoundation
import AppKit
import ApplicationServices
import AudioCore
import CapabilityCore
import Carbon
import Foundation
import ServiceManagement
import SnippetCore
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptHistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let text: String
    let languageCode: String
    let mode: String

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        languageCode: String,
        mode: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.languageCode = languageCode
        self.mode = mode
    }
}

enum PermissionStatus: String {
    case granted = "Erteilt"
    case denied = "Verweigert"
    case notDetermined = "Noch nicht geprüft"
    case restricted = "Eingeschränkt"

    var label: String {
        rawValue
    }

    var color: Color {
        switch self {
        case .granted:
            return .green
        case .denied:
            return .orange
        case .notDetermined:
            return .secondary
        case .restricted:
            return .orange
        }
    }

    static func microphone(from status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized:
            return .granted
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .notDetermined
        }
    }

    static func accessibility(isTrusted: Bool) -> PermissionStatus {
        isTrusted ? .granted : .denied
    }
}

@MainActor
final class VoiceModelOperationStore: ObservableObject {
    @Published private(set) var states: [String: VoiceModelOperationKind] = [:]

    func replaceStates(_ states: [String: VoiceModelOperationKind]) {
        self.states = states
    }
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
    var onStatus: ((String) -> Void)? { get set }
    var onDiagnostic: ((String) -> Void)? { get set }
    var onDebugEvent: ((String) -> Void)? { get set }
    var onTranscript: ((String) -> Void)? { get set }
    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)? { get set }
    var onSessionActivityChanged: ((Bool) -> Void)? { get set }
    var onPermissionInteractionFinished: (() -> Void)? { get set }

    func releaseModelBeforeRemoval(modelID: String) throws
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

protocol AIRemoteProviderSecretStoring: AnyObject {
    func saveAPIKey(_ key: String, providerID: String) throws
    func loadAPIKey(providerID: String) -> String?
    func removeAPIKey(providerID: String)
}

enum LiveRewriteScope: String, CaseIterable, Identifiable {
    case currentSentence
    case currentSentenceAndPreviousSentence
    case currentSentenceAndTwoPreviousSentences
    case currentParagraph

    var id: String { rawValue }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        if interfaceLanguageCode == "en" {
            switch self {
            case .currentSentence:
                return "Current sentence only"
            case .currentSentenceAndPreviousSentence:
                return "Current sentence + 1 previous sentence"
            case .currentSentenceAndTwoPreviousSentences:
                return "Current sentence + 2 previous sentences"
            case .currentParagraph:
                return "Current paragraph"
            }
        } else {
            switch self {
            case .currentSentence:
                return "Nur aktueller Satz"
            case .currentSentenceAndPreviousSentence:
                return "Aktueller Satz + 1 vorheriger Satz"
            case .currentSentenceAndTwoPreviousSentences:
                return "Aktueller Satz + 2 vorherige Sätze"
            case .currentParagraph:
                return "Ganzer aktueller Absatz"
            }
        }
    }

    var maximumMutableCharacterCount: Int {
        switch self {
        case .currentSentence:
            return 40
        case .currentSentenceAndPreviousSentence:
            return 72
        case .currentSentenceAndTwoPreviousSentences:
            return 128
        case .currentParagraph:
            return 220
        }
    }
}

enum VoiceModelActiveDuration: String, CaseIterable, Identifiable {
    case oneMinute
    case fiveMinutes
    case fifteenMinutes
    case forever

    var id: String { rawValue }

    var seconds: TimeInterval? {
        switch self {
        case .oneMinute:
            return 60
        case .fiveMinutes:
            return 5 * 60
        case .fifteenMinutes:
            return 15 * 60
        case .forever:
            return nil
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        if interfaceLanguageCode == "en" {
            switch self {
            case .oneMinute:
                return "1 minute"
            case .fiveMinutes:
                return "5 minutes"
            case .fifteenMinutes:
                return "15 minutes"
            case .forever:
                return "Forever"
            }
        } else {
            switch self {
            case .oneMinute:
                return "1 Minute"
            case .fiveMinutes:
                return "5 Minuten"
            case .fifteenMinutes:
                return "15 Minuten"
            case .forever:
                return "Für immer"
            }
        }
    }
}

enum HistoryRetentionPolicy: String, CaseIterable, Identifiable {
    case sevenDays
    case thirtyDays
    case ninetyDays
    case forever

    var id: String { rawValue }

    var retainedDays: Int? {
        switch self {
        case .sevenDays:
            return 7
        case .thirtyDays:
            return 30
        case .ninetyDays:
            return 90
        case .forever:
            return nil
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        if interfaceLanguageCode == "en" {
            switch self {
            case .sevenDays:
                return "7 days"
            case .thirtyDays:
                return "30 days"
            case .ninetyDays:
                return "90 days"
            case .forever:
                return "Forever"
            }
        } else {
            switch self {
            case .sevenDays:
                return "7 Tage"
            case .thirtyDays:
                return "30 Tage"
            case .ninetyDays:
                return "90 Tage"
            case .forever:
                return "Für immer"
            }
        }
    }
}

@MainActor
final class MacAppState: ObservableObject {
    private(set) var voiceSelectionRevision: UInt64 = 0

    @Published var streamingEnabled: Bool {
        didSet {
            userDefaults.set(streamingEnabled, forKey: MacAppPreferencesStore.Keys.streamingEnabled)
        }
    }

    @Published var selectedLanguage: DictationLanguage {
        didSet {
            if oldValue != selectedLanguage { voiceSelectionRevision &+= 1 }
            userDefaults.set(selectedLanguage.rawValue, forKey: MacAppPreferencesStore.Keys.selectedLanguage)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var translationOutputMode: TranslationOutputMode {
        didSet {
            userDefaults.set(
                translationOutputMode.rawValue, forKey: MacAppPreferencesStore.Keys.translationOutputMode)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var visibleMenuBarLanguages: [String] {
        didSet {
            userDefaults.set(
                visibleMenuBarLanguages, forKey: MacAppPreferencesStore.Keys.visibleMenuBarLanguages)
            sanitizeVisibleMenuBarLanguages()
        }
    }

    @Published var performanceProfile: DictationPerformance {
        didSet {
            userDefaults.set(
                performanceProfile.rawValue, forKey: MacAppPreferencesStore.Keys.performanceProfile)
        }
    }

    @Published var autoResolveVoiceModelConflicts: Bool {
        didSet {
            userDefaults.set(
                autoResolveVoiceModelConflicts,
                forKey: MacAppPreferencesStore.Keys.autoResolveVoiceModelConflicts)
        }
    }

    @Published var selectedVoiceProviderID: String {
        didSet {
            if oldValue != selectedVoiceProviderID { voiceSelectionRevision &+= 1 }
            userDefaults.set(
                selectedVoiceProviderID, forKey: MacAppPreferencesStore.Keys.selectedVoiceProviderID)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var selectedVoiceModelID: String {
        didSet {
            if oldValue != selectedVoiceModelID { voiceSelectionRevision &+= 1 }
            userDefaults.set(selectedVoiceModelID, forKey: MacAppPreferencesStore.Keys.selectedVoiceModelID)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var voiceLanguageOverrides: [VoiceLanguageOverride] {
        didSet {
            if oldValue != voiceLanguageOverrides { voiceSelectionRevision &+= 1 }
            persistVoiceLanguageOverrides()
        }
    }

    @Published var selectedHotkey: HotkeyBinding {
        didSet {
            userDefaults.set(selectedHotkey.rawValue, forKey: MacAppPreferencesStore.Keys.selectedHotkey)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var toggleShortcutEnabled: Bool {
        didSet {
            userDefaults.set(toggleShortcutEnabled, forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var holdToDictateEnabled: Bool {
        didSet {
            userDefaults.set(holdToDictateEnabled, forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var holdShortcut: HotkeyBinding {
        didSet {
            userDefaults.set(holdShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.holdShortcut)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var cancelShortcutEnabled: Bool {
        didSet {
            userDefaults.set(cancelShortcutEnabled, forKey: MacAppPreferencesStore.Keys.cancelShortcutEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var cancelShortcut: HotkeyBinding {
        didSet {
            userDefaults.set(cancelShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.cancelShortcut)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var modeSwitchShortcutEnabled: Bool {
        didSet {
            userDefaults.set(
                modeSwitchShortcutEnabled, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcutEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var modeSwitchShortcut: HotkeyBinding {
        didSet {
            userDefaults.set(
                modeSwitchShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcut)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var finalResultDeliveryMode: FinalResultDeliveryMode {
        didSet {
            userDefaults.set(
                finalResultDeliveryMode.rawValue, forKey: MacAppPreferencesStore.Keys.finalResultDeliveryMode)
        }
    }

    @Published var clipboardFallbackWhenNoTarget: Bool {
        didSet {
            userDefaults.set(
                clipboardFallbackWhenNoTarget,
                forKey: MacAppPreferencesStore.Keys.clipboardFallbackWhenNoTarget)
        }
    }

    @Published var liveRewriteScope: LiveRewriteScope {
        didSet {
            userDefaults.set(liveRewriteScope.rawValue, forKey: MacAppPreferencesStore.Keys.liveRewriteScope)
        }
    }

    @Published var showMenuBarShortcutHints: Bool {
        didSet {
            userDefaults.set(
                showMenuBarShortcutHints, forKey: MacAppPreferencesStore.Keys.showMenuBarShortcutHints)
        }
    }

    @Published var compactMenuBarDesign: Bool {
        didSet {
            userDefaults.set(compactMenuBarDesign, forKey: MacAppPreferencesStore.Keys.compactMenuBarDesign)
        }
    }

    @Published var showInDock: Bool {
        didSet {
            userDefaults.set(showInDock, forKey: MacAppPreferencesStore.Keys.showInDock)
            let policyApplied = applyActivationPolicy()
            if policyApplied {
                scheduleSettingsReopenAfterDockPolicyChange()
            }
        }
    }

    @Published var launchOnLoginEnabled: Bool {
        didSet {
            userDefaults.set(launchOnLoginEnabled, forKey: MacAppPreferencesStore.Keys.launchOnLoginEnabled)
            syncLaunchOnLogin()
        }
    }

    @Published var automaticallyCheckForUpdates: Bool {
        didSet {
            userDefaults.set(
                automaticallyCheckForUpdates, forKey: MacAppPreferencesStore.Keys.automaticallyCheckForUpdates)
            syncAutomaticUpdateChecks()
        }
    }

    @Published var debugModeEnabled: Bool {
        didSet {
            userDefaults.set(debugModeEnabled, forKey: MacAppPreferencesStore.Keys.debugModeEnabled)
            if debugModeEnabled {
                appendDebug("debug-mode.enabled")
            } else {
                appendAudit("debug-mode.disabled")
            }
        }
    }

    @Published var aiProcessingEnabled: Bool {
        didSet {
            userDefaults.set(aiProcessingEnabled, forKey: MacAppPreferencesStore.Keys.aiProcessingEnabled)
        }
    }

    @Published var selectedAIModelID: String? {
        didSet {
            userDefaults.set(selectedAIModelID, forKey: MacAppPreferencesStore.Keys.selectedAIModelID)
            rebuildAIProcessingStack(reason: "model-selection")
        }
    }

    @Published var aiProcessingApplyDuringLiveInsertion: Bool {
        didSet {
            userDefaults.set(
                aiProcessingApplyDuringLiveInsertion,
                forKey: MacAppPreferencesStore.Keys.aiProcessingApplyDuringLiveInsertion)
        }
    }

    @Published var aiProcessingApplyToFinalResult: Bool {
        didSet {
            userDefaults.set(
                aiProcessingApplyToFinalResult,
                forKey: MacAppPreferencesStore.Keys.aiProcessingApplyToFinalResult)
        }
    }

    @Published var aiTaskCleanupEnabled: Bool {
        didSet {
            userDefaults.set(aiTaskCleanupEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskCleanupEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiTaskToneEnabled: Bool {
        didSet {
            userDefaults.set(aiTaskToneEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskToneEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiTaskSalutationEnabled: Bool {
        didSet {
            userDefaults.set(
                aiTaskSalutationEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskSalutationEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiTaskFormatEnabled: Bool {
        didSet {
            userDefaults.set(aiTaskFormatEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskFormatEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiRevisionGoal: AIRevisionGoal {
        didSet {
            userDefaults.set(aiRevisionGoal.rawValue, forKey: MacAppPreferencesStore.Keys.aiRevisionGoal)
        }
    }

    @Published var aiFormattingMode: AIFormattingMode {
        didSet {
            userDefaults.set(aiFormattingMode.rawValue, forKey: MacAppPreferencesStore.Keys.aiFormattingMode)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiWritingStyle: AIWritingStyle {
        didSet {
            if !aiFormattingMode.allowedWritingStyles.contains(aiWritingStyle) {
                aiWritingStyle = .none
                return
            }
            userDefaults.set(aiWritingStyle.rawValue, forKey: MacAppPreferencesStore.Keys.aiWritingStyle)
        }
    }

    @Published var aiSalutation: AISalutation {
        didSet {
            if !aiFormattingMode.supportsSalutation && aiSalutation != .none {
                aiSalutation = .none
                return
            }
            userDefaults.set(aiSalutation.rawValue, forKey: MacAppPreferencesStore.Keys.aiSalutation)
        }
    }

    /// 0...1 — stärkere Bereinigung nach rechts; nur sinnvoll bei aktiver Bereinigungs-Aufgabe.
    @Published var aiCleanupIntensity: Double {
        didSet {
            let clamped = min(1, max(0, aiCleanupIntensity))
            if clamped != aiCleanupIntensity {
                aiCleanupIntensity = clamped
                return
            }
            userDefaults.set(aiCleanupIntensity, forKey: MacAppPreferencesStore.Keys.aiCleanupIntensity)
        }
    }

    @Published var voiceModelActiveDuration: VoiceModelActiveDuration {
        didSet {
            userDefaults.set(
                voiceModelActiveDuration.rawValue, forKey: MacAppPreferencesStore.Keys.voiceModelActiveDuration
            )
            dictationRuntime.setVoiceModelActiveDuration(voiceModelActiveDuration)
        }
    }

    @Published var automaticMicrophoneGainBoost: Bool {
        didSet {
            userDefaults.set(
                automaticMicrophoneGainBoost, forKey: MacAppPreferencesStore.Keys.automaticMicrophoneGainBoost)
        }
    }

    @Published var silenceRemovalEnabled: Bool {
        didSet {
            userDefaults.set(silenceRemovalEnabled, forKey: MacAppPreferencesStore.Keys.silenceRemovalEnabled)
        }
    }

    @Published var dynamicNormalizationEnabled: Bool {
        didSet {
            userDefaults.set(
                dynamicNormalizationEnabled, forKey: MacAppPreferencesStore.Keys.dynamicNormalizationEnabled)
        }
    }

    @Published var noiseSuppressionLevel: Double {
        didSet {
            userDefaults.set(noiseSuppressionLevel, forKey: MacAppPreferencesStore.Keys.noiseSuppressionLevel)
        }
    }

    @Published var soundEffectsEnabled: Bool {
        didSet {
            userDefaults.set(soundEffectsEnabled, forKey: MacAppPreferencesStore.Keys.soundEffectsEnabled)
        }
    }

    @Published var soundEffectsVolume: Double {
        didSet {
            userDefaults.set(soundEffectsVolume, forKey: MacAppPreferencesStore.Keys.soundEffectsVolume)
        }
    }

    @Published var historyRetentionPolicy: HistoryRetentionPolicy {
        didSet {
            userDefaults.set(
                historyRetentionPolicy.rawValue, forKey: MacAppPreferencesStore.Keys.historyRetentionPolicy)
            pruneHistoryIfNeeded()
        }
    }

    @Published var audioRetentionPolicy: AudioRetentionPolicy {
        didSet {
            userDefaults.set(audioRetentionPolicy.rawValue, forKey: MacAppPreferencesStore.Keys.audioRetentionPolicy)
            dictationJobs.setAudioRetentionPolicy(audioRetentionPolicy)
        }
    }

    @Published var autoSendAfterPaste: Bool {
        didSet {
            userDefaults.set(autoSendAfterPaste, forKey: MacAppPreferencesStore.Keys.autoSendAfterPaste)
        }
    }

    @Published var restoreClipboardAfterPaste: Bool {
        didSet {
            userDefaults.set(
                restoreClipboardAfterPaste, forKey: MacAppPreferencesStore.Keys.restoreClipboardAfterPaste)
        }
    }

    @Published var simulateKeypresses: Bool {
        didSet {
            userDefaults.set(simulateKeypresses, forKey: MacAppPreferencesStore.Keys.simulateKeypresses)
        }
    }

    @Published var muteMusicWhileDictating: Bool {
        didSet {
            userDefaults.set(
                muteMusicWhileDictating, forKey: MacAppPreferencesStore.Keys.muteMusicWhileDictating)
        }
    }

    @Published var contextAwarenessMode: ContextAwarenessMode {
        didSet {
            userDefaults.set(
                contextAwarenessMode.rawValue, forKey: MacAppPreferencesStore.Keys.contextAwarenessMode)
        }
    }

    @Published var dictionaryAutoAddEnabled: Bool {
        didSet {
            userDefaults.set(
                dictionaryAutoAddEnabled, forKey: MacAppPreferencesStore.Keys.dictionaryAutoAddEnabled)
        }
    }

    @Published var remoteProviders: [AIRemoteProviderConfiguration] = [] {
        didSet {
            persistRemoteProviders()
            rebuildAIProcessingStack(reason: "remote-providers-updated")
        }
    }

    @Published var selectedRemoteProviderID: String? {
        didSet {
            userDefaults.set(
                selectedRemoteProviderID, forKey: MacAppPreferencesStore.Keys.selectedRemoteProviderID)
            remoteProviderAPIKeyDraft =
                selectedRemoteProviderID.flatMap {
                    aiRemoteProviderSecretStore.loadAPIKey(providerID: $0)
                } ?? ""
        }
    }

    @Published var remoteProviderAPIKeyDraft: String = ""
    @Published var selectedSettingsTab: SettingsTab = .general

    @Published var snippetRules: [SnippetRule] = []
    @Published var dictionaryTerms: [DictionaryTerm] = []
    @Published var dictionaryReviewQueue: [DictionaryReviewCandidate] = []
    @Published var transcriptHistory: [TranscriptHistoryEntry] = []
    @Published private(set) var recoverableDictations: [RecoverableDictationSummary] = []
    @Published private(set) var recoverableDictationsLoadError: String?
    @Published private(set) var reprocessingDictationID: UUID?
    @Published private(set) var aiModels: [AIModelDescriptor] = []
    @Published private(set) var voiceProviders: [VoiceProviderDescriptor] = []
    @Published private(set) var voiceModels: [VoiceModelDescriptor] = []
    @Published private(set) var installedVoiceModelFileNames: Set<String> = []
    let voiceModelOperationStore = VoiceModelOperationStore()

    @Published var recordingStatus: String = "Idle"
    @Published var diagnosticsText: String = "Initializing ASR runtime..."
    @Published var debugLogText: String = ""
    @Published var capabilitySummary: String = ""
    @Published var lastTranscript: String = ""
    @Published var microphonePermissionStatus: PermissionStatus = .notDetermined
    @Published var accessibilityPermissionStatus: PermissionStatus = .notDetermined

    @Published var updaterStatusText: String = "Updater wird initialisiert..."
    @Published var updaterConfigured: Bool = false
    @Published var updaterFeedURLText: String = ""
    @Published var isSessionActive: Bool = false

    private let userDefaults: UserDefaults
    private let preferencesStore: MacAppPreferencesStore
    private let sessionConfigurationBuilder: SessionConfigurationBuilder
    private let runtimeComposition: DictationRuntimeComposition?
    private let hotkeyManager: GlobalHotkeyRegistering
    let dictationRuntime: DictationRuntimeControlling
    let dictationJobs: DictationJobPersistenceControlling
    let dictationReprocessor: DictationReprocessingControlling
    private let snippetStore: SnippetStore
    private let dictionaryStore: PersonalDictionaryStoring
    private let historyStore: TranscriptHistoryStoring
    private let auditLogger: AuditLogging
    private let debugLogger: AuditLogging
    private let permissionController: PermissionControlling
    private let capabilityProfiler = CapabilityProfiler()
    private let aiRemoteProviderSecretStore: AIRemoteProviderSecretStoring
    private let runtimeEventBridge: DictationRuntimeEventBridging
    private let relaxDictationRequirementsForTests: Bool
    private let voiceModelInstaller = VoiceModelInstaller()
    let onboardingStore: OnboardingStore
    private var aiProcessingService = AIProcessingService()
    private let appConfiguration: MacAppConfiguration

    private var permissionCoordinator: PermissionCoordinator!
    private var appLifecycleCoordinator: AppLifecycleCoordinator!
    private var operationalRefreshCoordinator: AppOperationalRefreshCoordinator!
    var sessionEntryController: SessionEntryController!
    private var transcriptHistoryController: TranscriptHistoryController!
    private var diagnosticsController: DiagnosticsController!
    private var snippetController: SnippetController!
    var aiProviderController: AIProviderController!
    var speechModelController: SpeechModelController!
    private var dockPolicySettingsReopenWorkItem: DispatchWorkItem?
    var checkForUpdatesHandler: (() -> Void)?
    var openSettingsHandler: (() -> Void)?
    lazy var persistenceFacade = MacAppStatePersistenceFacade(
        loadSnippets: { [unowned self] in
            self.snippetController.loadSnippets()
        },
        persistSnippets: { [unowned self] in
            self.snippetController.persistSnippets()
        },
        loadHistory: { [unowned self] in
            self.transcriptHistoryController.loadHistory()
        },
        loadDictionarySnapshot: { [unowned self] in
            try self.dictionaryStore.load()
        },
        saveDictionarySnapshot: { [unowned self] terms, reviewQueue in
            try self.dictionaryStore.save(terms: terms, reviewQueue: reviewQueue)
        },
        importDictionarySnapshot: { [unowned self] url in
            try self.dictionaryStore.importSnapshot(from: url)
        },
        exportDictionarySnapshot: { [unowned self] snapshot, url in
            try self.dictionaryStore.exportSnapshot(snapshot, to: url)
        },
        currentDictionaryTerms: { [unowned self] in
            self.dictionaryTerms
        },
        setDictionaryTerms: { [unowned self] terms in
            self.dictionaryTerms = terms
        },
        currentDictionaryReviewQueue: { [unowned self] in
            self.dictionaryReviewQueue
        },
        setDictionaryReviewQueue: { [unowned self] reviewQueue in
            self.dictionaryReviewQueue = reviewQueue
        },
        appendDiagnostic: { [unowned self] line in
            self.appendDiagnostic(line)
        },
        appendAudit: { [unowned self] line in
            self.appendAudit(line)
        },
        fileDialogPresenter: DictionaryFileDialogPresenter()
    )
    lazy var lifecyclePolicyFacade = MacAppStateLifecyclePolicyFacade(
        appConfiguration: self.appConfiguration,
        appendDiagnostic: { [unowned self] line in
            self.appendDiagnostic(line)
        },
        currentOpenSettingsHandler: { [unowned self] in
            self.openSettingsHandler
        },
        currentDockPolicySettingsReopenWorkItem: { [unowned self] in
            self.dockPolicySettingsReopenWorkItem
        },
        setDockPolicySettingsReopenWorkItem: { [unowned self] workItem in
            self.dockPolicySettingsReopenWorkItem = workItem
        }
    )
    lazy var hotkeyRegistrationFacade = MacAppStateHotkeyFacade(hotkeyManager: hotkeyManager)

    init(
        userDefaults: UserDefaults = .standard,
        configuration: MacAppConfiguration = .load(),
        permissionController: PermissionControlling = PermissionController(),
        dictationRuntime: DictationRuntimeControlling? = nil,
        dictationJobs: DictationJobPersistenceControlling? = nil,
        dictationReprocessor: DictationReprocessingControlling? = nil,
        runtimeEventBridge: DictationRuntimeEventBridging = DictationRuntimeEventBridge(),
        hotkeyManager: GlobalHotkeyRegistering = GlobalHotkeyManager(),
        historyStore: TranscriptHistoryStoring? = nil,
        aiRemoteProviderSecretStore: AIRemoteProviderSecretStoring = AIRemoteProviderSecretStore(),
        storageRootDirectory: URL? = nil,
        skipStartupSystemHooks: Bool = false
    ) {
        self.userDefaults = userDefaults
        self.appConfiguration = configuration
        self.permissionController = permissionController
        let defaultComposition: DictationRuntimeComposition? = dictationRuntime == nil
            ? DictationRuntimeFactory.make(storageRootDirectory: storageRootDirectory)
            : nil
        self.runtimeComposition = defaultComposition
        guard let resolvedRuntime = dictationRuntime ?? defaultComposition?.runtime else {
            preconditionFailure("MacAppState requires a dictation runtime implementation.")
        }
        self.dictationRuntime = resolvedRuntime
        guard let resolvedJobs = dictationJobs
                ?? defaultComposition?.jobs
                ?? resolvedRuntime as? DictationJobPersistenceControlling else {
            preconditionFailure("MacAppState requires a dictation job persistence implementation.")
        }
        self.dictationJobs = resolvedJobs
        guard let resolvedReprocessor = dictationReprocessor
                ?? defaultComposition?.reprocessor
                ?? resolvedRuntime as? DictationReprocessingControlling else {
            preconditionFailure("MacAppState requires a dictation reprocessing implementation.")
        }
        self.dictationReprocessor = resolvedReprocessor
        self.runtimeEventBridge = runtimeEventBridge
        self.hotkeyManager = hotkeyManager
        self.aiRemoteProviderSecretStore = aiRemoteProviderSecretStore
        self.relaxDictationRequirementsForTests = skipStartupSystemHooks
        self.onboardingStore = OnboardingStore(userDefaults: userDefaults)
        self.preferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        self.sessionConfigurationBuilder = SessionConfigurationBuilder()

        let preferences = preferencesStore.loadInitialState(
            currentLaunchOnLoginEnabled: Self.currentLaunchOnLoginEnabled())

        self.streamingEnabled = preferences.streamingEnabled
        self.selectedLanguage = preferences.selectedLanguage
        self.translationOutputMode = preferences.translationOutputMode
        self.visibleMenuBarLanguages = preferences.visibleMenuBarLanguages
        self.performanceProfile = preferences.performanceProfile
        self.autoResolveVoiceModelConflicts = preferences.autoResolveVoiceModelConflicts
        self.selectedVoiceProviderID = preferences.selectedVoiceProviderID
        self.selectedVoiceModelID = preferences.selectedVoiceModelID
        self.voiceLanguageOverrides = preferences.voiceLanguageOverrides
        self.selectedHotkey = preferences.selectedHotkey
        self.toggleShortcutEnabled = preferences.toggleShortcutEnabled
        self.holdToDictateEnabled = preferences.holdToDictateEnabled
        self.holdShortcut = preferences.holdShortcut
        self.cancelShortcutEnabled = preferences.cancelShortcutEnabled
        self.cancelShortcut = preferences.cancelShortcut
        self.modeSwitchShortcutEnabled = preferences.modeSwitchShortcutEnabled
        self.modeSwitchShortcut = preferences.modeSwitchShortcut
        self.finalResultDeliveryMode = preferences.finalResultDeliveryMode
        self.clipboardFallbackWhenNoTarget = preferences.clipboardFallbackWhenNoTarget
        self.liveRewriteScope = preferences.liveRewriteScope
        self.showMenuBarShortcutHints = preferences.showMenuBarShortcutHints
        self.compactMenuBarDesign = preferences.compactMenuBarDesign
        self.showInDock = preferences.showInDock
        self.launchOnLoginEnabled = preferences.launchOnLoginEnabled
        self.automaticallyCheckForUpdates = preferences.automaticallyCheckForUpdates
        self.debugModeEnabled = preferences.debugModeEnabled
        self.aiProcessingEnabled = preferences.aiProcessingEnabled
        self.selectedAIModelID = preferences.selectedAIModelID
        self.aiProcessingApplyDuringLiveInsertion = preferences.aiProcessingApplyDuringLiveInsertion
        self.aiProcessingApplyToFinalResult = preferences.aiProcessingApplyToFinalResult
        self.aiTaskCleanupEnabled = preferences.aiTaskCleanupEnabled
        self.aiTaskToneEnabled = preferences.aiTaskToneEnabled
        self.aiTaskSalutationEnabled = preferences.aiTaskSalutationEnabled
        self.aiTaskFormatEnabled = preferences.aiTaskFormatEnabled
        self.aiRevisionGoal = preferences.aiRevisionGoal
        self.aiFormattingMode = preferences.aiFormattingMode
        self.aiWritingStyle = preferences.aiWritingStyle
        self.aiSalutation = preferences.aiSalutation
        self.aiCleanupIntensity = preferences.aiCleanupIntensity
        self.voiceModelActiveDuration = preferences.voiceModelActiveDuration
        self.automaticMicrophoneGainBoost = preferences.automaticMicrophoneGainBoost
        self.silenceRemovalEnabled = preferences.silenceRemovalEnabled
        self.dynamicNormalizationEnabled = preferences.dynamicNormalizationEnabled
        self.noiseSuppressionLevel = preferences.noiseSuppressionLevel
        self.soundEffectsEnabled = preferences.soundEffectsEnabled
        self.soundEffectsVolume = preferences.soundEffectsVolume
        self.historyRetentionPolicy = preferences.historyRetentionPolicy
        self.audioRetentionPolicy = preferences.audioRetentionPolicy
        self.autoSendAfterPaste = preferences.autoSendAfterPaste
        self.restoreClipboardAfterPaste = preferences.restoreClipboardAfterPaste
        self.simulateKeypresses = preferences.simulateKeypresses
        self.muteMusicWhileDictating = preferences.muteMusicWhileDictating
        self.contextAwarenessMode = preferences.contextAwarenessMode
        self.dictionaryAutoAddEnabled = preferences.dictionaryAutoAddEnabled
        self.remoteProviders = preferences.remoteProviders
        self.selectedRemoteProviderID = preferences.selectedRemoteProviderID

        self.snippetStore = SnippetStore(
            fileURL: AppShellStoragePaths.snippetStorageURL(rootDirectory: storageRootDirectory)
        )
        self.dictionaryStore = PersonalDictionaryStore(
            fileURL: AppShellStoragePaths.dictionaryStorageURL(rootDirectory: storageRootDirectory)
        )
        self.historyStore =
            historyStore
            ?? TranscriptHistoryStore(
                fileURL: AppShellStoragePaths.historyStorageURL(rootDirectory: storageRootDirectory)
            )
        self.auditLogger = AuditLogger(
            fileURL: AppShellStoragePaths.auditLogStorageURL(rootDirectory: storageRootDirectory)
        )
        self.debugLogger = AuditLogger(
            fileURL: AppShellStoragePaths.debugLogStorageURL(rootDirectory: storageRootDirectory)
        )
        self.remoteProviderAPIKeyDraft =
            preferences.selectedRemoteProviderID.flatMap {
                aiRemoteProviderSecretStore.loadAPIKey(providerID: $0)
            } ?? ""

        self.diagnosticsController = DiagnosticsController(
            auditLogger: self.auditLogger,
            debugLogger: self.debugLogger,
            currentRecordingStatus: { [weak self] in
                self?.recordingStatus ?? "Idle"
            },
            currentPermissionSummary: { [weak self] in
                self?.permissionSummary ?? ""
            },
            currentCapabilitySummary: { [weak self] in
                self?.capabilitySummary ?? ""
            },
            currentUpdaterStatusText: { [weak self] in
                self?.updaterStatusText ?? ""
            },
            currentDebugModeEnabled: { [weak self] in
                self?.debugModeEnabled ?? false
            },
            currentDiagnosticsText: { [weak self] in
                self?.diagnosticsText ?? ""
            },
            currentDebugLogText: { [weak self] in
                self?.debugLogText ?? ""
            },
            setDiagnosticsText: { [weak self] value in
                self?.diagnosticsText = value
            },
            setDebugLogText: { [weak self] value in
                self?.debugLogText = value
            }
        )

        self.permissionCoordinator = PermissionCoordinator(
            permissionController: permissionController,
            dictationRuntime: self.dictationRuntime,
            currentMicrophonePermissionStatus: { [weak self] in
                self?.microphonePermissionStatus ?? .notDetermined
            },
            setMicrophonePermissionStatus: { [weak self] status in
                self?.microphonePermissionStatus = status
            },
            currentAccessibilityPermissionStatus: { [weak self] in
                self?.accessibilityPermissionStatus ?? .notDetermined
            },
            setAccessibilityPermissionStatus: { [weak self] status in
                self?.accessibilityPermissionStatus = status
            },
            registerSelectedHotkey: { [weak self] force in
                self?.registerSelectedHotkey(force: force)
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            },
            appendDebug: { [weak self] line in
                self?.appendDebug(line)
            },
            isDebugModeEnabled: { [weak self] in
                self?.debugModeEnabled ?? false
            }
        )

        self.operationalRefreshCoordinator = AppOperationalRefreshCoordinator(
            registerSelectedHotkey: { [weak self] force in
                self?.registerSelectedHotkey(force: force)
            },
            updateCapabilitySummary: { [weak self] in
                self?.updateCapabilitySummary()
            },
            rebuildAIProcessingStack: { [weak self] reason in
                self?.rebuildAIProcessingStack(reason: reason)
            },
            refreshPermissionsAfterExternalEvent: { [weak self] reason in
                self?.permissionCoordinator.refreshPermissionsAfterExternalEvent(reason: reason)
            },
            prepareRuntime: { [weak self] in
                self?.dictationRuntime.prepareRuntime()
            },
            prepareRuntimeIfModelAvailable: { [weak self] in
                self?.dictationRuntime.prepareRuntimeIfModelAvailable()
            },
            updateUpdaterState: { [weak self] in
                self?.updateUpdaterState()
            },
            appendAudit: { [weak self] entry in
                self?.appendAudit(entry)
            }
        )

        let lifecycleCoordinator = AppLifecycleCoordinator(
            onRefreshPermissionStates: { [weak self] in
                self?.refreshPermissionStates()
            },
            onRefreshPermissionsAfterExternalEvent: { [weak self] reason in
                self?.permissionCoordinator.refreshPermissionsAfterExternalEvent(reason: reason)
            },
            onRefreshOperationalState: { [weak self] reason in
                self?.refreshOperationalState(reason: reason)
            }
        )
        self.appLifecycleCoordinator = lifecycleCoordinator

        self.sessionEntryController = SessionEntryController(
            dictationRuntime: self.dictationRuntime,
            currentStartOptions: { [weak self] in
                self?.currentStartOptions()
                    ?? DictationStartOptions(
                        mode: .finalize,
                        language: .german,
                        translationOutput: .original,
                        performance: .auto,
                        selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
                        selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
                        liveRewriteScope: .currentSentence,
                        snippetRules: [],
                        finalResultDeliveryMode: .insert,
                        clipboardFallbackWhenNoTarget: false,
                        simulateKeypresses: false,
                        restoreClipboardAfterPaste: false,
                        autoSendAfterPaste: false,
                        muteMusicWhileDictating: false,
                        asrInitialPrompt: nil,
                        dictionaryTerms: [],
                        liveContextText: nil,
                        finalContextText: nil,
                        aiProcessing: AIProcessingConfiguration(
                            enabled: false, selectedModelID: nil),
                        audioProcessing: AudioProcessingConfiguration(),
                        soundFeedback: SoundFeedbackConfiguration()
                    )
            },
            refreshPermissionStates: { [weak self] in
                self?.refreshPermissionStates()
            },
            dictationCapabilityAllowsDirectInsertion: { [weak self] in
                self?.dictationCapability.allowsDirectInsertion ?? false
            },
            lastExternalApplication: { lifecycleCoordinator.lastExternalApplication },
            appendAudit: { [weak self] line in
                self?.appendAudit(line)
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            },
            currentRecordingStatus: { [weak self] in
                self?.recordingStatus ?? "Idle"
            },
            currentSelectedLanguageRawValue: { [weak self] in
                self?.selectedLanguage.rawValue ?? DictationLanguage.german.rawValue
            },
            currentPerformanceProfileRawValue: { [weak self] in
                self?.performanceProfile.rawValue ?? DictationPerformance.auto.rawValue
            },
            currentDictationCapability: { [weak self] in
                self?.dictationCapability ?? .unavailable
            },
            canStartDictation: { [weak self] in
                guard let self else { return false }
                if self.relaxDictationRequirementsForTests {
                    return true
                }
                return self.onboardingStore.isComplete && self.isStandardModelInstalled
            },
            dictationBlockedReason: { [weak self] in
                self?.dictationBlockedReason
            },
            isSessionActive: { [weak self] in
                self?.isSessionActive ?? false
            },
            holdToDictateEnabled: { [weak self] in
                self?.holdToDictateEnabled ?? false
            }
        )

        self.transcriptHistoryController = TranscriptHistoryController(
            historyStore: self.historyStore,
            currentTranscriptHistory: { [weak self] in
                self?.transcriptHistory ?? []
            },
            setTranscriptHistory: { [weak self] entries in
                self?.transcriptHistory = entries
            },
            currentHistoryRetentionPolicy: { [weak self] in
                self?.historyRetentionPolicy ?? .forever
            },
            deletePersistentJob: { [weak jobs = self.dictationJobs] id in
                guard let jobs else {
                    throw NSError(
                        domain: "AppShell.TranscriptHistory",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Diktatspeicher ist nicht verfügbar."]
                    )
                }
                try jobs.deleteHistoryJob(id: id)
            },
            loadPersistentHistory: { [weak jobs = self.dictationJobs] in
                guard let jobs else {
                    throw NSError(
                        domain: "AppShell.TranscriptHistory",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "Diktatspeicher ist nicht verfügbar."]
                    )
                }
                return try jobs.loadCompletedHistoryEntries()
            },
            importLegacyHistory: { [weak jobs = self.dictationJobs] entries in
                guard let jobs else {
                    throw NSError(
                        domain: "AppShell.TranscriptHistory",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "Diktatspeicher ist nicht verfügbar."]
                    )
                }
                return try jobs.importLegacyHistoryEntries(entries)
            },
            retireLegacyHistory: { [historyStore = self.historyStore] in
                try historyStore.retireLegacyHistory()
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            },
            appendAudit: { [weak self] line in
                self?.appendAudit(line)
            }
        )

        self.snippetController = SnippetController(
            snippetStore: self.snippetStore,
            currentSnippetRules: { [weak self] in
                self?.snippetRules ?? []
            },
            setSnippetRules: { [weak self] rules in
                self?.snippetRules = rules
            },
            currentSelectedLanguageLocaleIdentifier: { [weak self] in
                self?.selectedLanguage.locale.identifier
                    ?? DictationLanguage.german.locale.identifier
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            },
            appendAudit: { [weak self] line in
                self?.appendAudit(line)
            }
        )

        self.aiProviderController = AIProviderController(
            aiRemoteProviderSecretStore: aiRemoteProviderSecretStore,
            dictationRuntime: self.dictationRuntime,
            currentRemoteProviders: { [weak self] in
                self?.remoteProviders ?? []
            },
            setRemoteProviders: { [weak self] providers in
                self?.remoteProviders = providers
            },
            currentSelectedRemoteProviderID: { [weak self] in
                self?.selectedRemoteProviderID
            },
            setSelectedRemoteProviderID: { [weak self] providerID in
                self?.selectedRemoteProviderID = providerID
            },
            currentRemoteProviderAPIKeyDraft: { [weak self] in
                self?.remoteProviderAPIKeyDraft ?? ""
            },
            setRemoteProviderAPIKeyDraft: { [weak self] apiKey in
                self?.remoteProviderAPIKeyDraft = apiKey
            },
            currentSelectedAIModelID: { [weak self] in
                self?.selectedAIModelID
            },
            setSelectedAIModelID: { [weak self] modelID in
                self?.selectedAIModelID = modelID
            },
            currentAIProcessingEnabled: { [weak self] in
                self?.aiProcessingEnabled ?? false
            },
            setAIProcessingEnabled: { [weak self] isEnabled in
                self?.aiProcessingEnabled = isEnabled
            },
            setAIModels: { [weak self] models in
                self?.aiModels = models
            },
            persistRemoteProviders: { [weak self] in
                self?.persistRemoteProviders()
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            },
            appendAudit: { [weak self] line in
                self?.appendAudit(line)
            }
        )

        self.speechModelController = SpeechModelController(
            voiceModelInstaller: self.voiceModelInstaller,
            currentSelectedLanguage: { [weak self] in
                self?.selectedLanguage ?? .german
            },
            setSelectedLanguage: { [weak self] language in
                self?.selectedLanguage = language
            },
            currentSelectedVoiceProviderID: { [weak self] in
                self?.selectedVoiceProviderID ?? LocalVoiceModelCatalog.defaultProviderID
            },
            setSelectedVoiceProviderID: { [weak self] providerID in
                self?.selectedVoiceProviderID = providerID
            },
            currentSelectedVoiceModelID: { [weak self] in
                self?.selectedVoiceModelID ?? LocalVoiceModelCatalog.defaultModelID
            },
            setSelectedVoiceModelID: { [weak self] modelID in
                self?.selectedVoiceModelID = modelID
            },
            currentVoiceLanguageOverrides: { [weak self] in
                self?.voiceLanguageOverrides ?? []
            },
            setVoiceLanguageOverrides: { [weak self] overrides in
                self?.voiceLanguageOverrides = overrides
            },
            currentVoiceProviders: { [weak self] in
                self?.voiceProviders ?? []
            },
            setVoiceProviders: { [weak self] providers in
                self?.voiceProviders = providers
            },
            currentVoiceModels: { [weak self] in
                self?.voiceModels ?? []
            },
            setVoiceModels: { [weak self] models in
                self?.voiceModels = models
            },
            currentInstalledVoiceModelFileNames: { [weak self] in
                self?.installedVoiceModelFileNames ?? []
            },
            setInstalledVoiceModelFileNames: { [weak self] fileNames in
                self?.installedVoiceModelFileNames = fileNames
            },
            currentVoiceModelOperationStates: { [weak self] in
                self?.voiceModelOperationStore.states ?? [:]
            },
            setVoiceModelOperationStates: { [weak self] states in
                self?.voiceModelOperationStore.replaceStates(states)
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            }
        )

        refreshVoiceModelCatalog()
        if skipStartupSystemHooks {
            onboardingStore.markComplete()
        } else {
            onboardingStore.migrateIfStandardModelAlreadyInstalled()
        }
        sanitizeAIProcessingSelections()
        sanitizeSpeechModelSelections()
        sanitizeVisibleMenuBarLanguages()

        runtimeEventBridge.connect(
            runtime: self.dictationRuntime,
            handlers: DictationRuntimeEventHandlers(
                handleStatus: { [weak self] status in
                    self?.recordingStatus = status
                    if status != "Recording" {
                        self?.sessionEntryController.resetHoldSessionActive()
                    }
                },
                handleDiagnostic: { [weak self] diagnostic in
                    self?.appendDiagnostic(diagnostic)
                },
                handleDebugEvent: { [weak self] diagnostic in
                    self?.appendDebug(diagnostic)
                },
                handleTranscript: { [weak self] transcript in
                    self?.lastTranscript = transcript
                },
                handleFinalTranscript: { [weak self] event in
                    self?.transcriptHistoryController.handleFinalTranscript(event)
                    self?.handleDictionaryCandidatesIfNeeded(from: event)
                },
                handleSessionActivityChanged: { [weak self] isActive in
                    self?.isSessionActive = isActive
                    if !isActive {
                        self?.sessionEntryController.resetHoldSessionActive()
                    }
                },
                handlePermissionInteractionFinished: { [weak self] in
                    self?.permissionCoordinator
                        .refreshPermissionStatesAfterUserFacingPermissionStep()
                }
            )
        )

        hotkeyManager.onToggle = { [weak self] in
            self?.sessionEntryController.toggleTranscriptionFromUI()
        }
        hotkeyManager.onHoldPress = { [weak self] in
            self?.sessionEntryController.handleHoldShortcutPressed()
        }
        hotkeyManager.onHoldRelease = { [weak self] in
            self?.sessionEntryController.handleHoldShortcutReleased()
        }
        hotkeyManager.onCancel = { [weak self] in
            self?.cancelTranscriptionFromUI()
        }
        hotkeyManager.onModeSwitch = { [weak self] in
            self?.toggleDictationModeFromShortcut()
        }
        registerSelectedHotkey(force: true)

        loadSnippets()
        loadDictionary()
        let startupMaintenance = AppStartupMaintenanceCoordinator(
            operations: AppStartupMaintenanceOperations(jobs: self.dictationJobs)
        ).perform(audioRetentionPolicy: self.audioRetentionPolicy)
        for event in startupMaintenance.events {
            switch event {
            case .pendingDeletionsCompleted(let count):
                appendDiagnostic("\(count) ausstehende Diktatlöschungen wurden beim Start abgeschlossen.")
            case .pendingDeletionCleanupFailed(let message):
                appendDiagnostic(message)
            case .orphanedAudioRemoved(let count):
                appendDiagnostic("\(count) verwaiste Audioartefakte wurden beim Start entfernt.")
            case .orphanedAudioCleanupFailed(let message):
                appendDiagnostic("Verwaiste Audioartefakte konnten nicht bereinigt werden: \(message)")
            case .orphanedJobsInterrupted(let count):
                appendDiagnostic(
                    "\(count) unterbrochene Diktate sind für eine manuelle Wiederaufnahme gesichert."
                )
            case .orphanedJobsCheckFailed(let message):
                appendDiagnostic("Unterbrochene Diktate konnten nicht geprüft werden: \(message)")
            }
        }
        transcriptHistoryController.loadHistory()
        refreshRecoverableDictations()
        updateCapabilitySummary()
        rebuildAIProcessingStack(reason: "initial-load")
        updateUpdaterState()
        self.dictationRuntime.setVoiceModelActiveDuration(voiceModelActiveDuration)
        if SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: selectedVoiceModel?.runtime) {
            self.dictationRuntime.prepareRuntime()
            if onboardingStore.isComplete {
                self.dictationRuntime.prepareRuntimeIfModelAvailable()
            }
        }
        refreshPermissionStates()
        permissionCoordinator.beginLaunchPermissionStabilization()
        if !skipStartupSystemHooks {
            DispatchQueue.main.async { [weak self] in
                self?.refreshPermissionStates()
            }
            applyActivationPolicy()
            syncLaunchOnLogin()
            lifecycleCoordinator.start()
        }
    }

    deinit {
        dockPolicySettingsReopenWorkItem?.cancel()
    }

    func onboardingDidComplete() {
        if SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: selectedVoiceModel?.runtime) {
            dictationRuntime.prepareRuntimeIfModelAvailable()
        }
        appendAudit("onboarding.completed")
    }

    private func sanitizeAIProcessingSelections() {
        let normalized = AIProcessingSelectionPolicy.normalize(
            AIProcessingSelection(
                cleanupEnabled: aiTaskCleanupEnabled,
                toneEnabled: aiTaskToneEnabled,
                salutationEnabled: aiTaskSalutationEnabled,
                formatEnabled: aiTaskFormatEnabled,
                cleanupIntensity: aiCleanupIntensity,
                formattingMode: aiFormattingMode,
                writingStyle: aiWritingStyle,
                salutation: aiSalutation,
                revisionGoal: aiRevisionGoal
            )
        )

        if aiTaskCleanupEnabled != normalized.cleanupEnabled {
            aiTaskCleanupEnabled = normalized.cleanupEnabled
        }
        if aiCleanupIntensity != normalized.cleanupIntensity {
            aiCleanupIntensity = normalized.cleanupIntensity
        }
        if aiWritingStyle != normalized.writingStyle {
            aiWritingStyle = normalized.writingStyle
        }
        if aiSalutation != normalized.salutation {
            aiSalutation = normalized.salutation
        }
        if aiRevisionGoal != normalized.revisionGoal {
            aiRevisionGoal = normalized.revisionGoal
        }
    }

    private func sanitizeSpeechModelSelections() {
        speechModelController.sanitizeSpeechModelSelections()
    }

    func sanitizeVisibleMenuBarLanguages() {
        let allowed = Set(DictationLanguage.allCases.filter { $0 != .auto }.map(\.rawValue))
        var filtered = visibleMenuBarLanguages.filter { allowed.contains($0) }
        if filtered.isEmpty {
            filtered = DictationLanguage.allCases.filter { $0 != .auto }.map(\.rawValue)
        }
        if filtered != visibleMenuBarLanguages {
            visibleMenuBarLanguages = filtered
            userDefaults.set(filtered, forKey: MacAppPreferencesStore.Keys.visibleMenuBarLanguages)
        }
    }

    func openMicrophoneSettings() {
        permissionCoordinator.openMicrophoneSettings()
    }

    func openAccessibilitySettings() {
        permissionCoordinator.openAccessibilitySettings()
    }

    func addSnippet(trigger: String, replacement: String) {
        snippetController.addSnippet(trigger: trigger, replacement: replacement)
    }

    func removeSnippet(ruleID: UUID) {
        snippetController.removeSnippet(ruleID: ruleID)
    }

    func importSnippetsFromJSON() {
        snippetController.importSnippetsFromJSON()
    }

    func exportSnippetsToJSON() {
        snippetController.exportSnippetsToJSON()
    }

    func copyHistoryEntry(_ entry: TranscriptHistoryEntry) {
        transcriptHistoryController.copyHistoryEntry(entry)
    }

    func reloadTranscriptHistory() {
        transcriptHistoryController.loadHistory()
    }

    func setRecoverableDictations(_ dictations: [RecoverableDictationSummary]) {
        recoverableDictations = dictations
    }

    func setRecoverableDictationsLoadError(_ message: String?) {
        recoverableDictationsLoadError = message
    }

    func setReprocessingDictationID(_ id: UUID?) {
        reprocessingDictationID = id
    }

    func removeRecoverableDictation(_ id: UUID) {
        recoverableDictations.removeAll { $0.id == id }
    }

    func copyAllHistoryToClipboard() {
        transcriptHistoryController.copyAllHistoryToClipboard()
    }

    func exportHistoryAsText() {
        transcriptHistoryController.exportHistoryAsText()
    }

    func removeHistoryEntry(_ entryID: UUID) {
        transcriptHistoryController.removeHistoryEntry(entryID)
    }

    func clearHistory() {
        transcriptHistoryController.clearHistory()
    }

    func exportDiagnosticsReport() {
        diagnosticsController.exportDiagnosticsReport()
    }

    func exportAuditLog() {
        diagnosticsController.exportAuditLog()
    }

    /// Ein Block für die Zwischenablage: Diagnose + technisches Protokoll (z. B. Smoke-Test / Support).
    func diagnosticsAndDebugCombinedForClipboard() -> String {
        diagnosticsController.diagnosticsAndDebugCombinedForClipboard()
    }

    func exportDebugLog() {
        diagnosticsController.exportDebugLog()
    }

    func checkForUpdates() {
        checkForUpdatesHandler?()
        if checkForUpdatesHandler == nil {
            appendDiagnostic("Updater ist nicht konfiguriert.")
        }
    }

    private func pruneHistoryIfNeeded() {
        transcriptHistoryController.pruneHistoryIfNeeded()
    }

    private func updateCapabilitySummary() {
        let profile = capabilityProfiler.profile()
        let memoryGB = Double(profile.physicalMemoryBytes) / 1_073_741_824
        capabilitySummary =
            "CPU: \(profile.activeProcessorCount)/\(profile.processorCount), RAM: \(String(format: "%.1f", memoryGB)) GB, Thermal: \(profile.thermalState)"
    }

    func refreshPermissionStates() {
        permissionCoordinator.refreshPermissionStates()
    }

    /// Für UI-Einstiegspunkte (Settings/Menu): sofort + kurz verzögert neu lesen,
    /// weil TCC-Änderungen manchmal erst mit leichter Verzögerung sichtbar werden.
    func refreshPermissionStatesWithStabilization() {
        permissionCoordinator.refreshPermissionStatesAfterUserFacingPermissionStep()
    }

    private func refreshPermissionsAfterExternalEvent(reason: String) {
        permissionCoordinator.refreshPermissionsAfterExternalEvent(reason: reason)
    }

    /// TCC aktualisiert manchmal verzögert – einmal sofort und einmal kurz danach erneut lesen.
    private func refreshPermissionStatesAfterUserFacingPermissionStep() {
        permissionCoordinator.refreshPermissionStatesAfterUserFacingPermissionStep()
    }

    /// Aus den Einstellungen: System-Mikrofondialog oder Privacy-Panel.
    func requestMicrophoneAccessFromSettings() {
        permissionCoordinator.requestMicrophoneAccessFromSettings()
    }

    /// Aus den Einstellungen: AX-Bestätigungsdialog anstoßen und Status neu lesen.
    func requestAccessibilityAccessFromSettings() {
        permissionCoordinator.requestAccessibilityAccessFromSettings()
    }

    func appendDiagnostic(_ line: String) {
        diagnosticsController.appendDiagnostic(line)
    }

    private func appendDebug(_ line: String) {
        diagnosticsController.appendDebug(line)
    }

    func appendAudit(_ line: String) {
        diagnosticsController.appendAudit(line)
    }

    private func currentStartOptions() -> DictationStartOptions {
        sessionConfigurationBuilder.build(from: sessionConfigurationInput())
    }

    private func sessionConfigurationInput() -> SessionConfigurationInput {
        let liveContextText =
            contextAwarenessMode.appliesToLive
            ? bestEffortFocusedContextText(maxLength: 220)
            : nil
        let finalContextText =
            contextAwarenessMode.appliesToFinal
            ? bestEffortFocusedContextText(maxLength: 600)
            : nil

        return SessionConfigurationInput(
            streamingEnabled: streamingEnabled,
            selectedLanguage: selectedLanguage,
            translationOutputMode: translationOutputMode,
            performanceProfile: performanceProfile,
            selectedVoiceProviderID: selectedVoiceProviderID,
            selectedVoiceModelID: selectedVoiceModelID,
            voiceLanguageOverrides: voiceLanguageOverrides,
            voiceModels: voiceModels,
            installedVoiceModelFileNames: installedVoiceModelFileNames,
            liveRewriteScope: liveRewriteScope,
            snippetRules: snippetRules,
            finalResultDeliveryMode: finalResultDeliveryMode,
            clipboardFallbackWhenNoTarget: clipboardFallbackWhenNoTarget,
            simulateKeypresses: simulateKeypresses,
            restoreClipboardAfterPaste: restoreClipboardAfterPaste,
            autoSendAfterPaste: autoSendAfterPaste,
            muteMusicWhileDictating: muteMusicWhileDictating,
            asrInitialPrompt: buildDictionaryHintPrompt(),
            dictionaryTerms: dictionaryTerms.map(\.term),
            liveContextText: liveContextText,
            finalContextText: finalContextText,
            aiProcessing: aiProcessingConfiguration,
            audioProcessing: audioProcessingConfiguration,
            soundFeedback: soundFeedbackConfiguration
        )
    }

    private func refreshOperationalState(reason: String) {
        operationalRefreshCoordinator.refresh(
            reason: reason,
            selectedModelRuntime: selectedVoiceModel?.runtime,
            onboardingIsComplete: onboardingStore.isComplete
        )
    }

    private func persistRemoteProviders() {
        preferencesStore.saveRemoteProviders(remoteProviders)
    }

    private func persistVoiceLanguageOverrides() {
        preferencesStore.saveVoiceLanguageOverrides(voiceLanguageOverrides)
    }

    private func rebuildAIProcessingStack(reason: String) {
        aiProviderController.rebuildAIProcessingStack(reason: reason)
    }

    private static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }


}

extension DictationRuntime: DictationRuntimeControlling {}

extension GlobalHotkeyManager: GlobalHotkeyRegistering {}

extension AIRemoteProviderSecretStore: AIRemoteProviderSecretStoring {}
