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
import JobPersistence
import ServiceManagement
import SnippetCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MacAppState: ObservableObject {
    var voiceSelectionRevision: UInt64 { speechModelController.voiceSelectionRevision }

    func nemoSpeechRuntimeStatus() async -> NemoSpeechRuntimeStatus {
        await voiceModelInstaller.nemoRuntimeStatus()
    }

    var streamingEnabled: Bool {
        get { dictationModeSettingsController.settings.streamingEnabled }
        set { dictationModeSettingsController.setStreamingEnabled(newValue) }
    }

    var selectedLanguage: DictationLanguage {
        get { speechModelController.selectionSettings.selectedLanguage }
        set { speechModelController.setSelectedLanguage(newValue) }
    }

    var translationOutputMode: TranslationOutputMode {
        get { dictationModeSettingsController.settings.translationOutputMode }
        set {
            dictationModeSettingsController.setTranslationOutputMode(newValue)
            sanitizeSpeechModelSelections()
        }
    }

    var visibleMenuBarLanguages: [String] {
        get { menuBarPresentationSettingsController.settings.visibleLanguages }
        set { menuBarPresentationSettingsController.setVisibleLanguages(newValue) }
    }

    var performanceProfile: DictationPerformance {
        get { dictationModeSettingsController.settings.performanceProfile }
        set { dictationModeSettingsController.setPerformanceProfile(newValue) }
    }

    var autoResolveVoiceModelConflicts: Bool {
        get { dictationModeSettingsController.settings.autoResolveVoiceModelConflicts }
        set { dictationModeSettingsController.setAutoResolveVoiceModelConflicts(newValue) }
    }

    var selectedVoiceProviderID: String {
        get { speechModelController.selectionSettings.selectedVoiceProviderID }
        set { speechModelController.setSelectedVoiceProviderID(newValue) }
    }

    var selectedVoiceModelID: String {
        get { speechModelController.selectionSettings.selectedVoiceModelID }
        set { speechModelController.setSelectedVoiceModelID(newValue) }
    }

    var voiceLanguageOverrides: [VoiceLanguageOverride] {
        get { speechModelController.selectionSettings.voiceLanguageOverrides }
        set { speechModelController.setVoiceLanguageOverrides(newValue) }
    }

    var selectedHotkey: HotkeyBinding {
        get { hotkeySettingsController.settings.selectedHotkey }
        set { hotkeySettingsController.setSelectedHotkey(newValue) }
    }

    var toggleShortcutEnabled: Bool {
        get { hotkeySettingsController.settings.toggleShortcutEnabled }
        set { hotkeySettingsController.setToggleShortcutEnabled(newValue) }
    }

    var holdToDictateEnabled: Bool {
        get { hotkeySettingsController.settings.holdToDictateEnabled }
        set { hotkeySettingsController.setHoldToDictateEnabled(newValue) }
    }

    var holdShortcut: HotkeyBinding {
        get { hotkeySettingsController.settings.holdShortcut }
        set { hotkeySettingsController.setHoldShortcut(newValue) }
    }

    var cancelShortcutEnabled: Bool {
        get { hotkeySettingsController.settings.cancelShortcutEnabled }
        set { hotkeySettingsController.setCancelShortcutEnabled(newValue) }
    }

    var cancelShortcut: HotkeyBinding {
        get { hotkeySettingsController.settings.cancelShortcut }
        set { hotkeySettingsController.setCancelShortcut(newValue) }
    }

    var modeSwitchShortcutEnabled: Bool {
        get { hotkeySettingsController.settings.modeSwitchShortcutEnabled }
        set { hotkeySettingsController.setModeSwitchShortcutEnabled(newValue) }
    }

    var modeSwitchShortcut: HotkeyBinding {
        get { hotkeySettingsController.settings.modeSwitchShortcut }
        set { hotkeySettingsController.setModeSwitchShortcut(newValue) }
    }

    var finalResultDeliveryMode: FinalResultDeliveryMode {
        get { textDeliverySettingsController.settings.finalResultDeliveryMode }
        set { textDeliverySettingsController.setFinalResultDeliveryMode(newValue) }
    }

    var clipboardFallbackWhenNoTarget: Bool {
        get { textDeliverySettingsController.settings.clipboardFallbackWhenNoTarget }
        set { textDeliverySettingsController.setClipboardFallbackWhenNoTarget(newValue) }
    }

    var liveRewriteScope: LiveRewriteScope {
        get { aiProcessingSettingsController.liveRewriteScope }
        set { aiProcessingSettingsController.setLiveRewriteScope(newValue) }
    }

    var showMenuBarShortcutHints: Bool {
        get { menuBarPresentationSettingsController.settings.showShortcutHints }
        set { menuBarPresentationSettingsController.setShowShortcutHints(newValue) }
    }

    var compactMenuBarDesign: Bool {
        get { menuBarPresentationSettingsController.settings.compactDesign }
        set { menuBarPresentationSettingsController.setCompactDesign(newValue) }
    }

    var showInDock: Bool {
        get { appLifecycleSettingsController.settings.showInDock }
        set { appLifecycleSettingsController.setShowInDock(newValue) }
    }

    var launchOnLoginEnabled: Bool {
        get { appLifecycleSettingsController.settings.launchOnLoginEnabled }
        set { appLifecycleSettingsController.setLaunchOnLoginEnabled(newValue) }
    }

    var automaticallyCheckForUpdates: Bool {
        get { appLifecycleSettingsController.settings.automaticallyCheckForUpdates }
        set { appLifecycleSettingsController.setAutomaticallyCheckForUpdates(newValue) }
    }

    var voiceModelActiveDuration: VoiceModelActiveDuration {
        get { speechRuntimeSettingsController.voiceModelActiveDuration }
        set { speechRuntimeSettingsController.setVoiceModelActiveDuration(newValue) }
    }

    var automaticMicrophoneGainBoost: Bool {
        get { audioProcessingSettingsController.settings.automaticMicrophoneGainBoost }
        set { audioProcessingSettingsController.setAutomaticMicrophoneGainBoost(newValue) }
    }

    var silenceRemovalEnabled: Bool {
        get { audioProcessingSettingsController.settings.silenceRemovalEnabled }
        set { audioProcessingSettingsController.setSilenceRemovalEnabled(newValue) }
    }

    var dynamicNormalizationEnabled: Bool {
        get { audioProcessingSettingsController.settings.dynamicNormalizationEnabled }
        set { audioProcessingSettingsController.setDynamicNormalizationEnabled(newValue) }
    }

    var noiseSuppressionLevel: Double {
        get { audioProcessingSettingsController.settings.noiseSuppressionLevel }
        set { audioProcessingSettingsController.setNoiseSuppressionLevel(newValue) }
    }

    var soundEffectsEnabled: Bool {
        get { soundFeedbackSettingsController.settings.soundEffectsEnabled }
        set { soundFeedbackSettingsController.setSoundEffectsEnabled(newValue) }
    }

    var soundEffectsVolume: Double {
        get { soundFeedbackSettingsController.settings.soundEffectsVolume }
        set { soundFeedbackSettingsController.setSoundEffectsVolume(newValue) }
    }

    var historyRetentionPolicy: HistoryRetentionPolicy {
        get { dataRetentionSettingsController.settings.historyRetentionPolicy }
        set { dataRetentionSettingsController.setHistoryRetentionPolicy(newValue) }
    }

    var audioRetentionPolicy: AudioRetentionPolicy {
        get { dataRetentionSettingsController.settings.audioRetentionPolicy }
        set { dataRetentionSettingsController.setAudioRetentionPolicy(newValue) }
    }

    var autoSendAfterPaste: Bool {
        get { textDeliverySettingsController.settings.autoSendAfterPaste }
        set { textDeliverySettingsController.setAutoSendAfterPaste(newValue) }
    }

    var restoreClipboardAfterPaste: Bool {
        get { textDeliverySettingsController.settings.restoreClipboardAfterPaste }
        set { textDeliverySettingsController.setRestoreClipboardAfterPaste(newValue) }
    }

    var simulateKeypresses: Bool {
        get { textDeliverySettingsController.settings.simulateKeypresses }
        set { textDeliverySettingsController.setSimulateKeypresses(newValue) }
    }

    var muteMusicWhileDictating: Bool {
        get { dictationModeSettingsController.settings.muteMusicWhileDictating }
        set { dictationModeSettingsController.setMuteMusicWhileDictating(newValue) }
    }

    var contextAwarenessMode: ContextAwarenessMode {
        get { aiProcessingSettingsController.contextAwarenessMode }
        set { aiProcessingSettingsController.setContextAwarenessMode(newValue) }
    }

    var dictionaryAutoAddEnabled: Bool {
        get { personalDictionaryController.dictionaryAutoAddEnabled }
        set { personalDictionaryController.setDictionaryAutoAddEnabled(newValue) }
    }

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

    var recordingStatus: DictationRuntimeStatus {
        dictationStatusProjectionController.recordingStatus
    }
    var diagnosticsText: String { diagnosticsController.diagnosticsText }
    var debugLogText: String { diagnosticsController.debugLogText }
    var debugModeEnabled: Bool {
        get { diagnosticsController.debugModeEnabled }
        set { diagnosticsController.setDebugModeEnabled(newValue) }
    }
    @Published var capabilitySummary: String = ""
    var lastTranscript: String {
        dictationStatusProjectionController.lastTranscript
    }
    var microphonePermissionStatus: PermissionStatus {
        permissionCoordinator.microphonePermissionStatus
    }
    var accessibilityPermissionStatus: PermissionStatus {
        permissionCoordinator.accessibilityPermissionStatus
    }

    var updaterStatusText: String {
        lifecyclePolicyFacade.updaterStateSnapshot().statusText
    }
    var updaterConfigured: Bool {
        lifecyclePolicyFacade.updaterStateSnapshot().configured
    }
    var updaterFeedURLText: String {
        lifecyclePolicyFacade.updaterStateSnapshot().feedURLText
    }
    var isSessionActive: Bool {
        dictationStatusProjectionController.isSessionActive
    }

    private let preferencesStore: MacAppPreferencesStore
    private let initialSpeechModelSelection: SpeechModelSelectionSettingsSnapshot
    private let initialDataRetentionSettings: DataRetentionSettingsSnapshot
    private let initialVoiceModelActiveDuration: VoiceModelActiveDuration
    private let initialDebugModeEnabled: Bool
    private let initialDictionaryAutoAddEnabled: Bool
    let dictationModeSettingsController: DictationModeSettingsController
    let hotkeySettingsController: HotkeySettingsController
    let audioProcessingSettingsController: AudioProcessingSettingsController
    let textDeliverySettingsController: TextDeliverySettingsController
    let appLifecycleSettingsController: AppLifecycleSettingsController
    let soundFeedbackSettingsController: SoundFeedbackSettingsController
    private let menuBarPresentationSettingsController: MenuBarPresentationSettingsController
    let hotkeyManager: GlobalHotkeyRegistering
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
    private let dictationStatusProjectionController = DictationStatusProjectionController()
    private let relaxDictationRequirementsForTests: Bool
    private let voiceModelInstaller = VoiceModelInstaller()
    let aiProcessingSettingsController: AIProcessingSettingsController
    private var aiProviderControllerInitialSettings: AIProviderControllerInitialSettings?
    let onboardingStore: OnboardingStore
    private let appConfiguration: MacAppConfiguration
    private var startupTask: Task<Void, Never>?
    private lazy var appShellObservationBridge = AppShellObservationBridge { [weak self] in
        self?.objectWillChange.send()
    }

    private func currentDictationStartOptions(reprocessing: Bool = false) -> DictationStartOptions {
        let preferences = textDeliverySettingsController.targetPreferences
        let target = !reprocessing && accessibilityPermissionStatus == .granted && !isSessionActive
            && preferences.policy(for: streamingEnabled ? .streaming : .finalize) != .shortcut
            ? FocusedTextTargetService().resolveAvailableTextTarget() : nil
        let provider = DictationStartOptionsProvider(
            settingsSnapshot: { [unowned self] in
                SessionConfigurationSettingsSnapshot(
                    streamingEnabled: self.streamingEnabled,
                    selectedLanguage: self.selectedLanguage,
                    translationOutputMode: self.translationOutputMode,
                    performanceProfile: self.performanceProfile,
                    selectedVoiceProviderID: self.selectedVoiceProviderID,
                    selectedVoiceModelID: self.selectedVoiceModelID,
                    voiceLanguageOverrides: self.voiceLanguageOverrides,
                    voiceModels: self.voiceModels,
                    installedVoiceModelFileNames: self.installedVoiceModelFileNames,
                    liveRewriteScope: self.liveRewriteScope,
                    snippetRules: self.snippetRules,
                    finalResultDeliveryMode: self.finalResultDeliveryMode,
                    clipboardFallbackWhenNoTarget: self.clipboardFallbackWhenNoTarget,
                    simulateKeypresses: self.simulateKeypresses,
                    restoreClipboardAfterPaste: self.restoreClipboardAfterPaste,
                    autoSendAfterPaste: self.autoSendAfterPaste,
                    muteMusicWhileDictating: self.muteMusicWhileDictating,
                    dictionaryTerms: self.dictionaryTerms,
                    contextAwarenessMode: self.contextAwarenessMode,
                    aiProcessing: self.aiProcessingConfiguration,
                    audioProcessing: self.audioProcessingConfiguration,
                    soundFeedback: self.soundFeedbackConfiguration)
            },
            focusedContextText: { maxLength in
                guard let target else { return nil }
                return MacAppStateContextSuggestionFacade.contextWindow(
                    in: target.expectedValue, cursorLocation: target.insertionLocation, maxLength: maxLength)
            },
            dictionaryHintPrompt: { [unowned self] in
                self.buildDictionaryHintPrompt()
            })
        var options = reprocessing ? provider.currentReprocessingOptions() : provider.currentStartOptions()
        options.targetPreferences = preferences
        options.startTarget = target
        return options
    }

    private lazy var speechRuntimeSettingsController = SpeechRuntimeSettingsController(
        voiceModelActiveDuration: initialVoiceModelActiveDuration,
        preferencesStore: preferencesStore,
        setVoiceModelActiveDuration: { [unowned self] duration in
            self.dictationRuntime.setVoiceModelActiveDuration(duration)
        })

    private lazy var dataRetentionSettingsController = DataRetentionSettingsController(
        initialSettings: initialDataRetentionSettings,
        preferencesStore: preferencesStore,
        operations: DataRetentionSettingsOperations(
            pruneHistory: { [unowned self] in self.pruneHistoryIfNeeded() },
            setAudioRetentionPolicy: { [unowned self] policy in
                self.dictationJobs.setAudioRetentionPolicy(policy)
            }))

    private lazy var finalDictationEventCoordinator = FinalDictationEventCoordinator(
        operations: FinalDictationEventOperations(
            updateHistory: { [unowned self] event in
                self.transcriptHistoryController.handleFinalTranscript(event)
            },
            handleDictionaryCandidates: { [unowned self] event in
                self.personalDictionaryController.handleDictionaryCandidatesIfNeeded(from: event)
            }))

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
        revalidateHotkeys: { [weak self] in self?.registerSelectedHotkey(force: false) },
        updateCapabilitySummary: { [weak self] in self?.updateCapabilitySummary() },
        refreshPermissionsAfterExternalEvent: { [weak self] reason in
            self?.permissionCoordinator.refreshPermissionsAfterExternalEvent(reason: reason) ?? false
        },
        appendAudit: { [weak self] entry in self?.appendAudit(entry) }
    )
    private lazy var appLifecycleCoordinator = AppLifecycleCoordinator(
        workspaceNotificationCenter: NSWorkspace.shared.notificationCenter,
        notificationCenter: .default,
        onRefresh: { [weak self] event in self?.operationalRefreshCoordinator.refresh(event) }
    )
    lazy var sessionEntryController = SessionEntryController(
        dictationRuntime: dictationRuntime,
        currentStartOptions: { [weak self] in
            self?.currentDictationStartOptions()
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
            self?.dictationRuntime.isSessionRunning ?? false
        },
        holdToDictateEnabled: { [weak self] in
            self?.holdToDictateEnabled ?? false
        }
    )
    lazy var transcriptHistoryLoader = TranscriptHistoryLoader(
        browser: dictationJobs.historyBrowser,
        historyStore: historyStore,
        loadPersistentHistory: { [jobs = dictationJobs] in
            try jobs.loadCompletedHistoryEntries()
        },
        importLegacyHistory: { [jobs = dictationJobs] entries in
            try jobs.importLegacyHistoryEntries(entries)
        },
        deletePersistentJob: { [jobs = dictationJobs] id in
            try jobs.deleteHistoryJob(id: id)
        },
        retireLegacyHistory: { [historyStore] in
            try historyStore.retireLegacyHistory()
        }
    )
    private lazy var transcriptHistoryController = TranscriptHistoryController(
        historyLoader: transcriptHistoryLoader,
        historyStore: historyStore,
        initialTranscriptHistory: [],
        currentHistoryRetentionPolicy: { [weak self] in
            self?.historyRetentionPolicy ?? .forever
        },
        deletePersistentJob: { [jobs = dictationJobs] id in
            try jobs.deleteHistoryJob(id: id)
        },
        historyDeletionApplied: { [weak self] deletedJobIDs, remainingEntries in
            guard let self else { return }
            self.historyDeletionConfirmed(deletedJobIDs)
            self.dictationStatusProjectionController.clearTranscriptIfDeletedHistoryMatches(
                deletedJobIDs: deletedJobIDs,
                remainingEntries: remainingEntries
            )
        },
        appendDiagnostic: { [weak self] line in
            self?.appendDiagnostic(line)
        },
        appendAudit: { [weak self] line in
            self?.appendAudit(line)
        }
    )
    lazy var recoverableDictationsCoordinator = RecoverableDictationsCoordinator(
        loadRecoverableDictations: { [jobs = dictationJobs] in
            if let browser = jobs.historyBrowser {
                return try browser.recoveryPage(limit: TranscriptHistoryLoader.pageSize + 1, offset: 0)
            }
            return try jobs.loadRecoverableDictations()
        },
        reprocessDictation: { [weak self] jobID in
            guard let self else { throw CancellationError() }
            try await self.dictationReprocessor.reprocessDictation(jobID: jobID)
        },
        deleteDictation: { [weak self] jobID in
            guard let self else { throw CancellationError() }
            try self.dictationJobs.deleteHistoryJob(id: jobID)
            self.transcriptHistoryController.applyDeletion(jobID)
        },
        currentHistory: { [weak self] in self?.transcriptHistory ?? [] },
        reloadHistory: { [weak self] in await self?.transcriptHistoryController.loadHistory() },
        copyHistoryEntry: { [weak self] entry in self?.transcriptHistoryController.copyHistoryEntry(entry) },
        appendDiagnostic: { [weak self] message in self?.appendDiagnostic(message) }
    )
    private lazy var diagnosticsController = DiagnosticsController(
        auditLogger: auditLogger,
        debugLogger: debugLogger,
        preferencesStore: preferencesStore,
        initialDebugModeEnabled: initialDebugModeEnabled,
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
        preferencesStore: preferencesStore,
        initialDictionaryAutoAddEnabled: initialDictionaryAutoAddEnabled,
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
    lazy var speechModelController = makeSpeechModelController()

    private func makeSpeechModelController() -> SpeechModelController {
        return SpeechModelController(
            voiceModelInstaller: voiceModelInstaller,
            removalOperations: SpeechModelRemovalOperations(
                removeWhisperModel: { [voiceModelInstaller] descriptor in
                    _ = try await voiceModelInstaller.remove(descriptor)
                },
                removeNativeModel: { [voiceModelInstaller] descriptor in
                    try await voiceModelInstaller.removeNativeModel(descriptor)
                },
                refreshInstalledFileNames: { [voiceModelInstaller] in
                    try await voiceModelInstaller.installedVoiceModelFileNames()
                }),
            initialSelectionSettings: initialSpeechModelSelection,
            preferencesStore: preferencesStore,
            initialState: .empty(),
            appendDiagnostic: { [weak self] line in
                self?.appendDiagnostic(line)
            }
        )
    }

    lazy var speechModelRemovalActionCoordinator = SpeechModelRemovalActionCoordinator(
        operations: SpeechModelRemovalActionOperations(
            begin: { [unowned self] modelID in
                try self.dictationRuntime.beginModelRemoval(modelID: modelID)
            },
            end: { [unowned self] lease in
                self.dictationRuntime.endModelRemoval(lease)
            },
            remove: { [unowned self] descriptor in
                await self.speechModelController.removeVoiceModel(descriptor)
            },
            appendDiagnostic: { [unowned self] message in
                self.appendDiagnostic(message)
            }))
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
            await self.transcriptHistoryController.loadHistory()
        }
    )
    lazy var lifecyclePolicyFacade = MacAppStateLifecyclePolicyFacade(
        appConfiguration: self.appConfiguration,
        appendDiagnostic: { [unowned self] line in
            self.appendDiagnostic(line)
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
        let resolvedPreferencesStore = MacAppPreferencesStore(userDefaults: userDefaults)
        self.preferencesStore = resolvedPreferencesStore

        let preferences = resolvedPreferencesStore.loadInitialState(
            currentLaunchOnLoginEnabled: Self.currentLaunchOnLoginEnabled())
        self.initialSpeechModelSelection = SpeechModelSelectionSettingsSnapshot(
            selectedLanguage: preferences.selectedLanguage,
            selectedVoiceProviderID: preferences.selectedVoiceProviderID,
            selectedVoiceModelID: preferences.selectedVoiceModelID,
            voiceLanguageOverrides: preferences.voiceLanguageOverrides)
        self.initialDataRetentionSettings = DataRetentionSettingsSnapshot(preferences: preferences)
        self.initialVoiceModelActiveDuration = preferences.voiceModelActiveDuration
        self.initialDebugModeEnabled = preferences.debugModeEnabled
        self.initialDictionaryAutoAddEnabled = preferences.dictionaryAutoAddEnabled
        self.soundFeedbackSettingsController = SoundFeedbackSettingsController(
            initialSettings: SoundFeedbackSettingsSnapshot(preferences: preferences),
            preferencesStore: resolvedPreferencesStore)
        self.menuBarPresentationSettingsController = MenuBarPresentationSettingsController(
            initialSettings: MenuBarPresentationSettingsSnapshot(
                showShortcutHints: preferences.showMenuBarShortcutHints,
                compactDesign: preferences.compactMenuBarDesign,
                visibleLanguages: preferences.visibleMenuBarLanguages),
            preferencesStore: resolvedPreferencesStore)
        self.hotkeySettingsController = HotkeySettingsController(
            initialSettings: HotkeySettingsSnapshot(preferences: preferences),
            preferencesStore: resolvedPreferencesStore,
            onRegistrationRequested: { _ in })
        self.audioProcessingSettingsController = AudioProcessingSettingsController(
            initialSettings: AudioProcessingSettingsSnapshot(preferences: preferences),
            preferencesStore: resolvedPreferencesStore)
        self.textDeliverySettingsController = TextDeliverySettingsController(
            initialSettings: TextDeliverySettingsSnapshot(preferences: preferences),
            preferencesStore: resolvedPreferencesStore)
        self.aiProcessingSettingsController = AIProcessingSettingsController(
            initialSettings: AIProcessingSettingsSnapshot(
                enabled: preferences.aiProcessingEnabled,
                selectedModelID: preferences.selectedAIModelID,
                applyDuringLiveInsertion: preferences.aiProcessingApplyDuringLiveInsertion,
                applyToFinalResult: preferences.aiProcessingApplyToFinalResult,
                selection: AIProcessingSelection(
                    cleanupEnabled: preferences.aiTaskCleanupEnabled,
                    toneEnabled: preferences.aiTaskToneEnabled,
                    salutationEnabled: preferences.aiTaskSalutationEnabled,
                    formatEnabled: preferences.aiTaskFormatEnabled,
                    cleanupIntensity: preferences.aiCleanupIntensity,
                    formattingMode: preferences.aiFormattingMode,
                    writingStyle: preferences.aiWritingStyle,
                    salutation: preferences.aiSalutation,
                    revisionGoal: preferences.aiRevisionGoal
                )
            ),
            initialLiveRewriteScope: preferences.liveRewriteScope,
            initialContextAwarenessMode: preferences.contextAwarenessMode,
            preferencesStore: resolvedPreferencesStore
        )

        self.dictationModeSettingsController = DictationModeSettingsController(
            initialSettings: DictationModeSettingsSnapshot(preferences: preferences),
            preferencesStore: resolvedPreferencesStore)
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
        self.appLifecycleSettingsController = AppLifecycleSettingsController(
            initialSettings: AppLifecycleSettingsSnapshot(preferences: preferences),
            preferencesStore: resolvedPreferencesStore)
        refreshVoiceModelCatalog()
        if skipStartupSystemHooks {
            onboardingStore.markComplete()
        } else {
            onboardingStore.migrateIfStandardModelAlreadyInstalled()
        }
        sanitizeAIProcessingSelections()
        sanitizeSpeechModelSelections()
        sanitizeVisibleMenuBarLanguages()
        appShellObservationBridge.observe(diagnosticsController.objectWillChange)
        appShellObservationBridge.observe(transcriptHistoryController.objectWillChange)
        appShellObservationBridge.observe(personalDictionaryController.objectWillChange)
        appShellObservationBridge.observe(dictationStatusProjectionController.objectWillChange)

        runtimeEventBridge.connect(
            runtime: self.dictationRuntime,
            handlers: DictationRuntimeEventHandlers(
                handleStatus: { [weak self] status in
                    guard let self else { return }
                    self.dictationStatusProjectionController.updateRecordingStatus(status)
                    if status != .recording {
                        self.sessionEntryController.resetHoldSessionActive()
                    }
                },
                handleDiagnostic: { [weak self] diagnostic in
                    self?.appendDiagnostic(diagnostic)
                },
                handleDebugEvent: { [weak self] diagnostic in
                    self?.appendDebug(diagnostic)
                },
                handleTranscript: { [weak self] transcript in
                    self?.dictationStatusProjectionController.updateLastTranscript(transcript)
                },
                handleFinalTranscript: { [weak self] event in
                    self?.dictationStatusProjectionController.updateFinalTranscript(
                        event.text,
                        jobID: event.jobID
                    )
                    self?.finalDictationEventCoordinator.handle(event)
                },
                handleSessionActivityChanged: { [weak self] isActive in
                    guard let self else { return }
                    self.dictationStatusProjectionController.updateSessionActivity(isActive)
                    if !isActive {
                        self.sessionEntryController.resetHoldSessionActive()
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
        hotkeyManager.onBindTarget = { [weak self] in
            self?.dictationRuntime.bindFocusedTarget()
        }
        hotkeyManager.onModeSwitch = { [weak self] in
            self?.toggleDictationModeFromShortcut()
        }
        hotkeySettingsController.setRegistrationHandler { [weak self] settings in
            self?.registerSelectedHotkey(force: true, settings: settings)
        }
        appShellObservationBridge.observe(hotkeySettingsController.objectWillChange)
        appShellObservationBridge.observe(audioProcessingSettingsController.objectWillChange)
        appShellObservationBridge.observe(textDeliverySettingsController.objectWillChange)
        appShellObservationBridge.observe(appLifecycleSettingsController.objectWillChange)
        appShellObservationBridge.observe(menuBarPresentationSettingsController.objectWillChange)
        appLifecycleSettingsController.connect(effects: lifecyclePolicyFacade)
        registerSelectedHotkey(force: true)

        // Apply the persisted policy before presenting any window. Switching
        // regular/accessory policy during a system prompt can change focus.
        if !skipStartupSystemHooks { applyActivationPolicy() }
        startApplication(mode: skipStartupSystemHooks ? .isolatedTest : .standard)
    }

    private func startApplication(mode: AppStartupMode) {
        appShellObservationBridge.observe(snippetController.objectWillChange)
        observeAIProcessingSettingsController()

        let startupCoordinator = AppStartupCoordinator(
            operations: AppStartupOperations(
                data: AppStartupDataOperations(
                    loadSnippets: { self.loadSnippets() },
                    loadDictionary: { self.loadDictionary() },
                    performMaintenance: { [jobs = self.dictationJobs] policy in
                        await AppStartupMaintenanceCoordinator(
                            operations: AppStartupMaintenanceOperations(jobs: jobs))
                            .perform(audioRetentionPolicy: policy)
                    },
                    appendDiagnostic: { self.appendDiagnostic($0) },
                    loadHistory: { await self.transcriptHistoryController.loadHistory() },
                    refreshRecoverableDictations: { await self.refreshRecoverableDictations() },
                    updateCapabilitySummary: { self.updateCapabilitySummary() },
                    rebuildAIProcessingStack: { self.rebuildAIProcessingStack(reason: $0) }),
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
                    refreshPermissionStates: { self.permissionCoordinator.refreshPermissionStates() },
                    syncLaunchOnLogin: { self.syncLaunchOnLogin() },
                    startAppLifecycle: { self.appLifecycleCoordinator.start() })))

        let configuration = AppStartupConfiguration(
                audioRetentionPolicy: audioRetentionPolicy,
                selectedModelRuntime: selectedVoiceModel?.runtime,
                onboardingIsComplete: onboardingStore.isComplete,
                voiceModelActiveDuration: voiceModelActiveDuration,
                mode: mode)
        startupTask = Task { @MainActor in
            await startupCoordinator.start(configuration: configuration)
        }
    }

    func waitForStartup() async {
        await startupTask?.value
    }

    private func observeStartupControllers() {
        appShellObservationBridge.observe(dataRetentionSettingsController.objectWillChange)
        appShellObservationBridge.observe(speechRuntimeSettingsController.objectWillChange)
        appShellObservationBridge.observe(soundFeedbackSettingsController.objectWillChange)
        appShellObservationBridge.observe(permissionCoordinator.objectWillChange)
        appShellObservationBridge.observe(recoverableDictationsCoordinator.objectWillChange)
        appShellObservationBridge.observe(dictationModeSettingsController.objectWillChange)
        appShellObservationBridge.observe(aiProviderController.objectWillChange)
        appShellObservationBridge.observe(speechModelController.objectWillChange)
    }

    private func observeAIProcessingSettingsController() {
        appShellObservationBridge.observe(aiProcessingSettingsController.objectWillChange)
    }

    func observeUpdaterStatus(_ updaterController: SparkleUpdaterController) {
        appShellObservationBridge.observe(updaterController.objectWillChange)
    }

    func onboardingDidComplete() {
        if SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: selectedVoiceModel?.runtime) {
            dictationRuntime.prepareRuntimeIfModelAvailable()
        }
        appendAudit("onboarding.completed")
    }

    private func sanitizeAIProcessingSelections() {
        aiProcessingSettingsController.sanitizeSelections()
    }

    private func sanitizeSpeechModelSelections() {
        speechModelController.sanitizeSpeechModelSelections()
    }

    func isVoiceSelectionRevisionCurrent(_ revision: UInt64) -> Bool {
        speechModelController.isVoiceSelectionRevisionCurrent(revision)
    }

    func sanitizeVisibleMenuBarLanguages() {
        menuBarPresentationSettingsController.normalizeVisibleLanguages()
    }

    func toggleMenuBarPresentationLanguage(_ language: DictationLanguage) {
        menuBarPresentationSettingsController.toggleVisibleLanguage(language)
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

    func retranscribe(_ jobID: UUID) {
        processAgain(jobID, intent: .retranscribe(currentDictationStartOptions(reprocessing: true)))
    }

    func reprocessText(_ jobID: UUID) {
        processAgain(jobID, intent: .processText(currentDictationStartOptions(reprocessing: true)))
    }

    private func processAgain(_ jobID: UUID, intent: ReprocessingRequest.Intent) {
        recoverableDictationsCoordinator.perform(jobID) { [weak self] id in
            guard let self else { throw CancellationError() }
            try await self.dictationReprocessor.reprocessDictation(ReprocessingRequest(jobID: id, intent: intent))
        }
    }

    private func historyDeletionConfirmed(_ ids: Set<UUID>) {
        recoverableDictationsCoordinator.applyDeletion(ids)
    }

    func copyHistoryEntry(_ entry: TranscriptHistoryEntry) {
        transcriptHistoryController.copyHistoryEntry(entry)
    }

    func reloadTranscriptHistory() {
        transcriptHistoryController.requestHistoryReload()
    }

    func loadMoreTranscriptHistory() {
        transcriptHistoryController.loadMoreHistory()
    }

    var latestStoredHistoryText: String {
        transcriptHistoryController.latestHistoryEntry?.text ?? ""
    }

    func searchTranscriptHistory(_ query: String) {
        transcriptHistoryController.searchHistory(query)
    }

    var canLoadMoreTranscriptHistory: Bool {
        transcriptHistoryController.hasMoreHistory && !transcriptHistoryController.isLoadingMoreHistory
    }

    func resultRevisions(for jobID: UUID) async throws -> [DictationResultRevision] {
        try await transcriptHistoryController.resultRevisions(for: jobID)
    }

    func activateResultRevision(jobID: UUID, revisionID: UUID) async throws {
        try await transcriptHistoryController.activateResultRevision(jobID: jobID, revisionID: revisionID)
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
        permissionCoordinator.refreshPermissionsAfterExternalEvent(reason: "ui")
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
