import AIProcessingCore
import ASRCore
import AVFoundation
import AppKit
import ApplicationServices
import AudioCore
import CapabilityCore
import Carbon
import Combine
import Foundation
import ServiceManagement
import SnippetCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MacAppState: ObservableObject {
    var voiceSelectionRevision: UInt64 { speechModelController.voiceSelectionRevision }

    @Published var streamingEnabled: Bool {
        didSet {
            preferencesStore.save(streamingEnabled, forKey: MacAppPreferencesStore.Keys.streamingEnabled)
        }
    }

    @Published var selectedLanguage: DictationLanguage {
        didSet {
            speechModelController.recordVoiceSelectionChange(from: oldValue, to: selectedLanguage)
            preferencesStore.save(selectedLanguage.rawValue, forKey: MacAppPreferencesStore.Keys.selectedLanguage)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var translationOutputMode: TranslationOutputMode {
        didSet {
            preferencesStore.save(
                translationOutputMode.rawValue, forKey: MacAppPreferencesStore.Keys.translationOutputMode)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var visibleMenuBarLanguages: [String] {
        didSet {
            preferencesStore.save(
                visibleMenuBarLanguages, forKey: MacAppPreferencesStore.Keys.visibleMenuBarLanguages)
            sanitizeVisibleMenuBarLanguages()
        }
    }

    @Published var performanceProfile: DictationPerformance {
        didSet {
            preferencesStore.save(
                performanceProfile.rawValue, forKey: MacAppPreferencesStore.Keys.performanceProfile)
        }
    }

    @Published var autoResolveVoiceModelConflicts: Bool {
        didSet {
            preferencesStore.save(
                autoResolveVoiceModelConflicts,
                forKey: MacAppPreferencesStore.Keys.autoResolveVoiceModelConflicts)
        }
    }

    @Published var selectedVoiceProviderID: String {
        didSet {
            speechModelController.recordVoiceSelectionChange(from: oldValue, to: selectedVoiceProviderID)
            preferencesStore.save(
                selectedVoiceProviderID, forKey: MacAppPreferencesStore.Keys.selectedVoiceProviderID)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var selectedVoiceModelID: String {
        didSet {
            speechModelController.recordVoiceSelectionChange(from: oldValue, to: selectedVoiceModelID)
            preferencesStore.save(selectedVoiceModelID, forKey: MacAppPreferencesStore.Keys.selectedVoiceModelID)
            sanitizeSpeechModelSelections()
        }
    }

    @Published var voiceLanguageOverrides: [VoiceLanguageOverride] {
        didSet {
            speechModelController.recordVoiceSelectionChange(from: oldValue, to: voiceLanguageOverrides)
            persistVoiceLanguageOverrides()
        }
    }

    @Published var selectedHotkey: HotkeyBinding {
        didSet {
            preferencesStore.save(selectedHotkey.rawValue, forKey: MacAppPreferencesStore.Keys.selectedHotkey)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var toggleShortcutEnabled: Bool {
        didSet {
            preferencesStore.save(toggleShortcutEnabled, forKey: MacAppPreferencesStore.Keys.toggleShortcutEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var holdToDictateEnabled: Bool {
        didSet {
            preferencesStore.save(holdToDictateEnabled, forKey: MacAppPreferencesStore.Keys.holdToDictateEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var holdShortcut: HotkeyBinding {
        didSet {
            preferencesStore.save(holdShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.holdShortcut)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var cancelShortcutEnabled: Bool {
        didSet {
            preferencesStore.save(cancelShortcutEnabled, forKey: MacAppPreferencesStore.Keys.cancelShortcutEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var cancelShortcut: HotkeyBinding {
        didSet {
            preferencesStore.save(cancelShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.cancelShortcut)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var modeSwitchShortcutEnabled: Bool {
        didSet {
            preferencesStore.save(
                modeSwitchShortcutEnabled, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcutEnabled)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var modeSwitchShortcut: HotkeyBinding {
        didSet {
            preferencesStore.save(
                modeSwitchShortcut.rawValue, forKey: MacAppPreferencesStore.Keys.modeSwitchShortcut)
            registerSelectedHotkey(force: true)
        }
    }

    @Published var finalResultDeliveryMode: FinalResultDeliveryMode {
        didSet {
            preferencesStore.save(
                finalResultDeliveryMode.rawValue, forKey: MacAppPreferencesStore.Keys.finalResultDeliveryMode)
        }
    }

    @Published var clipboardFallbackWhenNoTarget: Bool {
        didSet {
            preferencesStore.save(
                clipboardFallbackWhenNoTarget,
                forKey: MacAppPreferencesStore.Keys.clipboardFallbackWhenNoTarget)
        }
    }

    @Published var liveRewriteScope: LiveRewriteScope {
        didSet {
            preferencesStore.save(liveRewriteScope.rawValue, forKey: MacAppPreferencesStore.Keys.liveRewriteScope)
        }
    }

    @Published var showMenuBarShortcutHints: Bool {
        didSet {
            preferencesStore.save(
                showMenuBarShortcutHints, forKey: MacAppPreferencesStore.Keys.showMenuBarShortcutHints)
        }
    }

    @Published var compactMenuBarDesign: Bool {
        didSet {
            preferencesStore.save(compactMenuBarDesign, forKey: MacAppPreferencesStore.Keys.compactMenuBarDesign)
        }
    }

    @Published var showInDock: Bool {
        didSet {
            preferencesStore.save(showInDock, forKey: MacAppPreferencesStore.Keys.showInDock)
            let policyApplied = applyActivationPolicy()
            if policyApplied {
                scheduleSettingsReopenAfterDockPolicyChange()
            }
        }
    }

    @Published var launchOnLoginEnabled: Bool {
        didSet {
            preferencesStore.save(launchOnLoginEnabled, forKey: MacAppPreferencesStore.Keys.launchOnLoginEnabled)
            syncLaunchOnLogin()
        }
    }

    @Published var automaticallyCheckForUpdates: Bool {
        didSet {
            preferencesStore.save(
                automaticallyCheckForUpdates, forKey: MacAppPreferencesStore.Keys.automaticallyCheckForUpdates)
            syncAutomaticUpdateChecks()
        }
    }

    @Published var debugModeEnabled: Bool {
        didSet {
            preferencesStore.save(debugModeEnabled, forKey: MacAppPreferencesStore.Keys.debugModeEnabled)
            if debugModeEnabled {
                appendDebug("debug-mode.enabled")
            } else {
                appendAudit("debug-mode.disabled")
            }
        }
    }

    @Published var aiProcessingEnabled: Bool {
        didSet {
            preferencesStore.save(aiProcessingEnabled, forKey: MacAppPreferencesStore.Keys.aiProcessingEnabled)
        }
    }

    @Published var selectedAIModelID: String? {
        didSet {
            preferencesStore.save(selectedAIModelID, forKey: MacAppPreferencesStore.Keys.selectedAIModelID)
            aiProviderController.selectedAIModelDidChange()
        }
    }

    @Published var aiProcessingApplyDuringLiveInsertion: Bool {
        didSet {
            preferencesStore.save(
                aiProcessingApplyDuringLiveInsertion,
                forKey: MacAppPreferencesStore.Keys.aiProcessingApplyDuringLiveInsertion)
        }
    }

    @Published var aiProcessingApplyToFinalResult: Bool {
        didSet {
            preferencesStore.save(
                aiProcessingApplyToFinalResult,
                forKey: MacAppPreferencesStore.Keys.aiProcessingApplyToFinalResult)
        }
    }

    @Published var aiTaskCleanupEnabled: Bool {
        didSet {
            preferencesStore.save(aiTaskCleanupEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskCleanupEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiTaskToneEnabled: Bool {
        didSet {
            preferencesStore.save(aiTaskToneEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskToneEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiTaskSalutationEnabled: Bool {
        didSet {
            preferencesStore.save(
                aiTaskSalutationEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskSalutationEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiTaskFormatEnabled: Bool {
        didSet {
            preferencesStore.save(aiTaskFormatEnabled, forKey: MacAppPreferencesStore.Keys.aiTaskFormatEnabled)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiRevisionGoal: AIRevisionGoal {
        didSet {
            preferencesStore.save(aiRevisionGoal.rawValue, forKey: MacAppPreferencesStore.Keys.aiRevisionGoal)
        }
    }

    @Published var aiFormattingMode: AIFormattingMode {
        didSet {
            preferencesStore.save(aiFormattingMode.rawValue, forKey: MacAppPreferencesStore.Keys.aiFormattingMode)
            sanitizeAIProcessingSelections()
        }
    }

    @Published var aiWritingStyle: AIWritingStyle {
        didSet {
            if !aiFormattingMode.allowedWritingStyles.contains(aiWritingStyle) {
                aiWritingStyle = .none
                return
            }
            preferencesStore.save(aiWritingStyle.rawValue, forKey: MacAppPreferencesStore.Keys.aiWritingStyle)
        }
    }

    @Published var aiSalutation: AISalutation {
        didSet {
            if !aiFormattingMode.supportsSalutation && aiSalutation != .none {
                aiSalutation = .none
                return
            }
            preferencesStore.save(aiSalutation.rawValue, forKey: MacAppPreferencesStore.Keys.aiSalutation)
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
            preferencesStore.save(aiCleanupIntensity, forKey: MacAppPreferencesStore.Keys.aiCleanupIntensity)
        }
    }

    @Published var voiceModelActiveDuration: VoiceModelActiveDuration {
        didSet {
            preferencesStore.save(
                voiceModelActiveDuration.rawValue, forKey: MacAppPreferencesStore.Keys.voiceModelActiveDuration
            )
            dictationRuntime.setVoiceModelActiveDuration(voiceModelActiveDuration)
        }
    }

    @Published var automaticMicrophoneGainBoost: Bool {
        didSet {
            preferencesStore.save(
                automaticMicrophoneGainBoost, forKey: MacAppPreferencesStore.Keys.automaticMicrophoneGainBoost)
        }
    }

    @Published var silenceRemovalEnabled: Bool {
        didSet {
            preferencesStore.save(silenceRemovalEnabled, forKey: MacAppPreferencesStore.Keys.silenceRemovalEnabled)
        }
    }

    @Published var dynamicNormalizationEnabled: Bool {
        didSet {
            preferencesStore.save(
                dynamicNormalizationEnabled, forKey: MacAppPreferencesStore.Keys.dynamicNormalizationEnabled)
        }
    }

    @Published var noiseSuppressionLevel: Double {
        didSet {
            preferencesStore.save(noiseSuppressionLevel, forKey: MacAppPreferencesStore.Keys.noiseSuppressionLevel)
        }
    }

    @Published var soundEffectsEnabled: Bool {
        didSet {
            preferencesStore.save(soundEffectsEnabled, forKey: MacAppPreferencesStore.Keys.soundEffectsEnabled)
        }
    }

    @Published var soundEffectsVolume: Double {
        didSet {
            preferencesStore.save(soundEffectsVolume, forKey: MacAppPreferencesStore.Keys.soundEffectsVolume)
        }
    }

    @Published var historyRetentionPolicy: HistoryRetentionPolicy {
        didSet {
            preferencesStore.save(
                historyRetentionPolicy.rawValue, forKey: MacAppPreferencesStore.Keys.historyRetentionPolicy)
            pruneHistoryIfNeeded()
        }
    }

    @Published var audioRetentionPolicy: AudioRetentionPolicy {
        didSet {
            preferencesStore.save(audioRetentionPolicy.rawValue, forKey: MacAppPreferencesStore.Keys.audioRetentionPolicy)
            dictationJobs.setAudioRetentionPolicy(audioRetentionPolicy)
        }
    }

    @Published var autoSendAfterPaste: Bool {
        didSet {
            preferencesStore.save(autoSendAfterPaste, forKey: MacAppPreferencesStore.Keys.autoSendAfterPaste)
        }
    }

    @Published var restoreClipboardAfterPaste: Bool {
        didSet {
            preferencesStore.save(
                restoreClipboardAfterPaste, forKey: MacAppPreferencesStore.Keys.restoreClipboardAfterPaste)
        }
    }

    @Published var simulateKeypresses: Bool {
        didSet {
            preferencesStore.save(simulateKeypresses, forKey: MacAppPreferencesStore.Keys.simulateKeypresses)
        }
    }

    @Published var muteMusicWhileDictating: Bool {
        didSet {
            preferencesStore.save(
                muteMusicWhileDictating, forKey: MacAppPreferencesStore.Keys.muteMusicWhileDictating)
        }
    }

    @Published var contextAwarenessMode: ContextAwarenessMode {
        didSet {
            preferencesStore.save(
                contextAwarenessMode.rawValue, forKey: MacAppPreferencesStore.Keys.contextAwarenessMode)
        }
    }

    @Published var dictionaryAutoAddEnabled: Bool {
        didSet {
            preferencesStore.save(
                dictionaryAutoAddEnabled, forKey: MacAppPreferencesStore.Keys.dictionaryAutoAddEnabled)
        }
    }

    @Published var remoteProviderAPIKeyDraft: String = ""
    @Published var selectedSettingsTab: SettingsTab = .general

    var remoteProviders: [AIRemoteProviderConfiguration] {
        aiProviderController.remoteProviders
    }
    var selectedRemoteProviderID: String? {
        aiProviderController.selectedRemoteProviderID
    }
    var snippetRules: [SnippetRule] {
        snippetController.snippetRules
    }
    var dictionaryTerms: [DictionaryTerm] {
        personalDictionaryController.dictionaryTerms
    }
    var dictionaryReviewQueue: [DictionaryReviewCandidate] {
        personalDictionaryController.dictionaryReviewQueue
    }
    var transcriptHistory: [TranscriptHistoryEntry] {
        transcriptHistoryController.transcriptHistory
    }
    var recoverableDictations: [RecoverableDictationSummary] {
        recoverableDictationsCoordinator.recoverableDictations
    }
    var recoverableDictationsLoadError: String? {
        recoverableDictationsCoordinator.recoverableDictationsLoadError
    }
    var reprocessingDictationID: UUID? {
        recoverableDictationsCoordinator.reprocessingDictationID
    }
    var aiModels: [AIModelDescriptor] {
        aiProviderController.aiModels
    }
    var voiceProviders: [VoiceProviderDescriptor] {
        speechModelController.voiceProviders
    }
    var voiceModels: [VoiceModelDescriptor] {
        speechModelController.voiceModels
    }
    var installedVoiceModelFileNames: Set<String> {
        speechModelController.installedVoiceModelFileNames
    }
    var voiceModelOperationStore: VoiceModelOperationStore {
        speechModelController.voiceModelOperationStore
    }

    @Published var recordingStatus: DictationRuntimeStatus = .idle
    var diagnosticsText: String { diagnosticsController.diagnosticsText }
    var debugLogText: String { diagnosticsController.debugLogText }
    @Published var capabilitySummary: String = ""
    @Published var lastTranscript: String = ""
    var microphonePermissionStatus: PermissionStatus {
        permissionCoordinator.microphonePermissionStatus
    }
    var accessibilityPermissionStatus: PermissionStatus {
        permissionCoordinator.accessibilityPermissionStatus
    }

    @Published var updaterStatusText: String = "Updater wird initialisiert..."
    @Published var updaterConfigured: Bool = false
    @Published var updaterFeedURLText: String = ""
    @Published var isSessionActive: Bool = false

    private let preferencesStore: MacAppPreferencesStore
    private let sessionConfigurationBuilder: SessionConfigurationBuilder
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
    private var aiProviderControllerInitialSettings: AIProviderControllerInitialSettings?
    let onboardingStore: OnboardingStore
    private let appConfiguration: MacAppConfiguration
    private var snippetControllerObservation: AnyCancellable?
    private var transcriptHistoryControllerObservation: AnyCancellable?
    private var permissionCoordinatorObservation: AnyCancellable?
    private var recoverableDictationsCoordinatorObservation: AnyCancellable?
    private var aiProviderControllerObservation: AnyCancellable?
    private var speechModelControllerObservation: AnyCancellable?
    private var diagnosticsControllerObservation: AnyCancellable?
    private var personalDictionaryControllerObservation: AnyCancellable?

    private lazy var permissionCoordinator = PermissionCoordinator(
        permissionController: permissionController,
        dictationRuntime: dictationRuntime,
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
    private lazy var operationalRefreshCoordinator = AppOperationalRefreshCoordinator(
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
    private lazy var appLifecycleCoordinator = AppLifecycleCoordinator(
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
    lazy var sessionEntryController = SessionEntryController(
        dictationRuntime: dictationRuntime,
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
                    aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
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
        lastExternalApplication: { [weak self] in
            self?.appLifecycleCoordinator.lastExternalApplication
        },
        activateApplication: { application in
            application.activate(options: [.activateAllWindows])
        },
        appendAudit: { [weak self] line in
            self?.appendAudit(line)
        },
        appendDiagnostic: { [weak self] line in
            self?.appendDiagnostic(line)
        },
        currentRecordingStatus: { [weak self] in
            self?.recordingStatus.displayValue ?? DictationRuntimeStatus.idle.displayValue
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
    private lazy var transcriptHistoryController = TranscriptHistoryController(
        historyStore: historyStore,
        initialTranscriptHistory: [],
        currentHistoryRetentionPolicy: { [weak self] in
            self?.historyRetentionPolicy ?? .forever
        },
        deletePersistentJob: { [weak jobs = dictationJobs] id in
            guard let jobs else {
                throw NSError(
                    domain: "AppShell.TranscriptHistory",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Diktatspeicher ist nicht verfügbar."]
                )
            }
            try jobs.deleteHistoryJob(id: id)
        },
        loadPersistentHistory: { [weak jobs = dictationJobs] in
            guard let jobs else {
                throw NSError(
                    domain: "AppShell.TranscriptHistory",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Diktatspeicher ist nicht verfügbar."]
                )
            }
            return try jobs.loadCompletedHistoryEntries()
        },
        importLegacyHistory: { [weak jobs = dictationJobs] entries in
            guard let jobs else {
                throw NSError(
                    domain: "AppShell.TranscriptHistory",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Diktatspeicher ist nicht verfügbar."]
                )
            }
            return try jobs.importLegacyHistoryEntries(entries)
        },
        retireLegacyHistory: { [historyStore] in
            try historyStore.retireLegacyHistory()
        },
        appendDiagnostic: { [weak self] line in
            self?.appendDiagnostic(line)
        },
        appendAudit: { [weak self] line in
            self?.appendAudit(line)
        }
    )
    lazy var recoverableDictationsCoordinator = RecoverableDictationsCoordinator(
        loadRecoverableDictations: { [weak self] in
            guard let self else { throw CancellationError() }
            return try self.dictationJobs.loadRecoverableDictations()
        },
        reprocessDictation: { [weak self] jobID in
            guard let self else { throw CancellationError() }
            try await self.dictationReprocessor.reprocessDictation(jobID: jobID)
        },
        deleteDictation: { [weak self] jobID in
            guard let self else { throw CancellationError() }
            try self.dictationJobs.deleteHistoryJob(id: jobID)
        },
        currentHistory: { [weak self] in self?.transcriptHistory ?? [] },
        reloadHistory: { [weak self] in self?.transcriptHistoryController.loadHistory() },
        copyHistoryEntry: { [weak self] entry in self?.transcriptHistoryController.copyHistoryEntry(entry) },
        appendDiagnostic: { [weak self] message in self?.appendDiagnostic(message) }
    )
    private lazy var diagnosticsController = DiagnosticsController(
        auditLogger: auditLogger,
        debugLogger: debugLogger,
        currentRecordingStatus: { [weak self] in
            self?.recordingStatus.displayValue ?? DictationRuntimeStatus.idle.displayValue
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
        }
    )
    private lazy var snippetController = SnippetController(
        snippetStore: snippetStore,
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
    private lazy var personalDictionaryController = PersonalDictionaryController(
        dictionaryStore: dictionaryStore,
        appendDiagnostic: { [weak self] line in
            self?.appendDiagnostic(line)
        },
        appendAudit: { [weak self] line in
            self?.appendAudit(line)
        },
        fileDialogPresenter: DictionaryFileDialogPresenter()
    )
    lazy var aiProviderController: AIProviderController = {
        let initialSettings = aiProviderControllerInitialSettings
            ?? AIProviderControllerInitialSettings(remoteProviders: [], selectedRemoteProviderID: nil)
        aiProviderControllerInitialSettings = nil
        return AIProviderController(
            aiRemoteProviderSecretStore: aiRemoteProviderSecretStore,
            dictationRuntime: dictationRuntime,
            remoteProviders: initialSettings.remoteProviders,
            selectedRemoteProviderID: initialSettings.selectedRemoteProviderID,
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
            persistRemoteProviders: { [weak self] providers in
                self?.preferencesStore.saveRemoteProviders(providers)
            },
            persistSelectedRemoteProviderID: { [weak self] providerID in
                self?.preferencesStore.save(
                    providerID,
                    forKey: MacAppPreferencesStore.Keys.selectedRemoteProviderID)
            },
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            },
            appendAudit: { [weak self] line in
                self?.appendAudit(line)
            }
        )
    }()
    lazy var speechModelController = SpeechModelController(
        voiceModelInstaller: voiceModelInstaller,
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
        initialState: .empty(),
        appendDiagnostic: { [weak self] line in
            self?.appendDiagnostic(line)
        }
    )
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
        }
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
        self.appConfiguration = configuration
        self.permissionController = permissionController
        let defaultComposition: DictationRuntimeComposition? = dictationRuntime == nil
            ? DictationRuntimeFactory.make(storageRootDirectory: storageRootDirectory)
            : nil
        guard let resolvedRuntime = dictationRuntime ?? defaultComposition?.runtime else {
            preconditionFailure("MacAppState requires a dictation runtime implementation.")
        }
        self.dictationRuntime = resolvedRuntime
        guard let resolvedJobs = dictationJobs
                ?? defaultComposition?.jobs else {
            preconditionFailure("MacAppState requires a dictation job persistence implementation.")
        }
        self.dictationJobs = resolvedJobs
        guard let resolvedReprocessor = dictationReprocessor
                ?? defaultComposition?.reprocessor else {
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
        self.aiProviderControllerInitialSettings = AIProviderControllerInitialSettings(
            remoteProviders: preferences.remoteProviders,
            selectedRemoteProviderID: preferences.selectedRemoteProviderID)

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
        refreshVoiceModelCatalog()
        if skipStartupSystemHooks {
            onboardingStore.markComplete()
        } else {
            onboardingStore.migrateIfStandardModelAlreadyInstalled()
        }
        sanitizeAIProcessingSelections()
        sanitizeSpeechModelSelections()
        sanitizeVisibleMenuBarLanguages()

        diagnosticsControllerObservation = diagnosticsController.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }

        transcriptHistoryControllerObservation = transcriptHistoryController.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }

        personalDictionaryControllerObservation = personalDictionaryController.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }

        runtimeEventBridge.connect(
            runtime: self.dictationRuntime,
            handlers: DictationRuntimeEventHandlers(
                handleStatus: { [weak self] status in
                    self?.recordingStatus = status
                    if status != .recording {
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

        startApplication(mode: skipStartupSystemHooks ? .isolatedTest : .standard)
    }

    private func startApplication(mode: AppStartupMode) {
        snippetControllerObservation = snippetController.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }

        let startupCoordinator = AppStartupCoordinator(
            operations: AppStartupOperations(
                data: AppStartupDataOperations(
                    loadSnippets: { self.loadSnippets() },
                    loadDictionary: { self.loadDictionary() },
                    performMaintenance: { policy in
                        AppStartupMaintenanceCoordinator(
                            operations: AppStartupMaintenanceOperations(jobs: self.dictationJobs))
                            .perform(audioRetentionPolicy: policy)
                    },
                    appendDiagnostic: { self.appendDiagnostic($0) },
                    loadHistory: { self.transcriptHistoryController.loadHistory() },
                    refreshRecoverableDictations: { self.refreshRecoverableDictations() },
                    updateCapabilitySummary: { self.updateCapabilitySummary() },
                    rebuildAIProcessingStack: { self.rebuildAIProcessingStack(reason: $0) },
                    updateUpdaterState: { self.updateUpdaterState() }),
                runtime: AppStartupRuntimeOperations(
                    setVoiceModelActiveDuration: {
                        self.dictationRuntime.setVoiceModelActiveDuration($0)
                    },
                    prepareRuntime: { self.dictationRuntime.prepareRuntime() },
                    prepareRuntimeIfModelAvailable: {
                        self.dictationRuntime.prepareRuntimeIfModelAvailable()
                    }),
                lifecycle: AppStartupLifecycleOperations(
                    installControllerObservations: { self.observeStartupControllers() },
                    refreshPermissionStates: { self.refreshPermissionStates() },
                    beginPermissionLaunchStabilization: {
                        self.permissionCoordinator.beginLaunchPermissionStabilization()
                    },
                    schedulePermissionRefresh: { [weak self] in
                        DispatchQueue.main.async { [weak self] in
                            self?.refreshPermissionStates()
                        }
                    },
                    applyActivationPolicy: { self.applyActivationPolicy() },
                    syncLaunchOnLogin: { self.syncLaunchOnLogin() },
                    startAppLifecycle: { self.appLifecycleCoordinator.start() })))

        startupCoordinator.start(
            configuration: AppStartupConfiguration(
                audioRetentionPolicy: audioRetentionPolicy,
                selectedModelRuntime: selectedVoiceModel?.runtime,
                onboardingIsComplete: onboardingStore.isComplete,
                voiceModelActiveDuration: voiceModelActiveDuration,
                mode: mode))
    }

    private func observeStartupControllers() {
        permissionCoordinatorObservation = permissionCoordinator.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
        recoverableDictationsCoordinatorObservation =
            recoverableDictationsCoordinator.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    self?.objectWillChange.send()
                }
            }
        aiProviderControllerObservation = aiProviderController.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
        speechModelControllerObservation = speechModelController.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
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

    func isVoiceSelectionRevisionCurrent(_ revision: UInt64) -> Bool {
        speechModelController.isVoiceSelectionRevisionCurrent(revision)
    }

    func sanitizeVisibleMenuBarLanguages() {
        let normalizedLanguages = VisibleMenuBarLanguagePolicy.normalize(visibleMenuBarLanguages)
        if normalizedLanguages != visibleMenuBarLanguages {
            visibleMenuBarLanguages = normalizedLanguages
            preferencesStore.save(
                normalizedLanguages,
                forKey: MacAppPreferencesStore.Keys.visibleMenuBarLanguages)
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
        let settings = SessionConfigurationSettingsSnapshot(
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
            dictionaryTerms: dictionaryTerms,
            contextAwarenessMode: contextAwarenessMode,
            aiProcessing: aiProcessingConfiguration,
            audioProcessing: audioProcessingConfiguration,
            soundFeedback: soundFeedbackConfiguration
        )

        return SessionConfigurationInputFactory().make(
            from: settings,
            focusedContextText: { maxLength in
                self.bestEffortFocusedContextText(maxLength: maxLength)
            },
            dictionaryHintPrompt: { self.buildDictionaryHintPrompt() }
        )
    }

    private func refreshOperationalState(reason: String) {
        operationalRefreshCoordinator.refresh(
            reason: reason,
            selectedModelRuntime: selectedVoiceModel?.runtime,
            onboardingIsComplete: onboardingStore.isComplete
        )
    }

    private func persistVoiceLanguageOverrides() {
        preferencesStore.saveVoiceLanguageOverrides(voiceLanguageOverrides)
    }

    private func rebuildAIProcessingStack(reason: String) {
        aiProviderController.rebuildAIProcessingStack(reason: reason)
    }

}

extension MacAppState {
    func addDictionaryTerm(
        _ rawTerm: String,
        category: DictionaryTermCategory,
        source: DictionaryTermSource = .manual,
        languageCode: String? = nil
    ) {
        personalDictionaryController.addDictionaryTerm(
            rawTerm,
            category: category,
            source: source,
            languageCode: languageCode
        )
    }

    func removeDictionaryTerm(termID: UUID) {
        personalDictionaryController.removeDictionaryTerm(termID: termID)
    }

    func updateDictionaryTerm(
        termID: UUID,
        term: String,
        category: DictionaryTermCategory,
        languageCode: String?
    ) {
        personalDictionaryController.updateDictionaryTerm(
            termID: termID,
            term: term,
            category: category,
            languageCode: languageCode
        )
    }

    func queueDictionaryCandidate(
        _ rawTerm: String,
        category: DictionaryTermCategory = .custom,
        languageCode: String? = nil
    ) {
        personalDictionaryController.queueDictionaryCandidate(
            rawTerm,
            category: category,
            languageCode: languageCode
        )
    }

    func approveDictionaryCandidate(_ candidateID: UUID) {
        personalDictionaryController.approveDictionaryCandidate(candidateID)
    }

    func rejectDictionaryCandidate(_ candidateID: UUID) {
        personalDictionaryController.rejectDictionaryCandidate(candidateID)
    }

    func importDictionaryFromJSON() {
        personalDictionaryController.importDictionaryFromJSON()
    }

    func exportDictionaryToJSON() {
        personalDictionaryController.exportDictionaryToJSON()
    }

    func loadDictionary() {
        personalDictionaryController.loadDictionary()
    }

    func persistDictionary() {
        personalDictionaryController.persistDictionary()
    }
}

extension DictationRuntime: DictationRuntimeControlling {}

extension GlobalHotkeyManager: GlobalHotkeyRegistering {}

extension AIRemoteProviderSecretStore: AIRemoteProviderSecretStoring {}
