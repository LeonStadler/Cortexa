import AIProcessingCore
import ASRCore
import AppKit

extension MacAppState {
    func bindUpdater(_ updaterController: SparkleUpdaterController) {
        lifecyclePolicyFacade.bindUpdater(updaterController)
        updaterConfigured = updaterController.isConfigured
        updaterStatusText = updaterController.statusText
        updaterFeedURLText = updaterController.feedURLDescription
        syncAutomaticUpdateChecks()
        checkForUpdatesHandler = { [weak self, weak updaterController] in
            updaterController?.checkForUpdates()
            self?.updaterStatusText = updaterController?.statusText ?? "Updater nicht verfügbar"
        }
    }

    func bindOpenSettingsHandler(_ handler: @escaping () -> Void) {
        openSettingsHandler = handler
    }

    func openSettingsWindow() {
        if let openSettingsHandler {
            openSettingsHandler()
        } else {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    func openHistorySettingsWindow() {
        selectedSettingsTab = .history
        openSettingsWindow()
    }

    func openAISettingsWindow() {
        selectedSettingsTab = .ai
        openSettingsWindow()
    }

    func toggleVisibleMenuBarLanguage(_ language: DictationLanguage) {
        guard language != .auto else { return }
        if visibleMenuBarLanguages.contains(language.rawValue) {
            visibleMenuBarLanguages.removeAll { $0 == language.rawValue }
        } else {
            visibleMenuBarLanguages.append(language.rawValue)
        }
        sanitizeVisibleMenuBarLanguages()
    }

    func cancelTranscriptionFromUI() {
        sessionEntryController.cancelPendingRestoreStart()
        appendAudit("session.cancel")
        sessionEntryController.cancelRuntime()
    }

    func refreshRecoverableDictations() {
        do {
            setRecoverableDictations(try dictationJobs.loadRecoverableDictations())
            setRecoverableDictationsLoadError(nil)
        } catch {
            setRecoverableDictationsLoadError(error.localizedDescription)
            appendDiagnostic("Wiederherstellbare Diktate konnten nicht geladen werden: \(error.localizedDescription)")
        }
    }

    func reprocessDictation(_ jobID: UUID) {
        guard reprocessingDictationID == nil else { return }
        setReprocessingDictationID(jobID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setReprocessingDictationID(nil) }
            do {
                try await self.dictationReprocessor.reprocessDictation(jobID: jobID)
                self.refreshRecoverableDictations()
                self.reloadTranscriptHistory()
            } catch is CancellationError {
                self.appendDiagnostic("Die Wiederverarbeitung wurde unterbrochen und kann erneut gestartet werden.")
                self.refreshRecoverableDictations()
            } catch {
                self.appendDiagnostic("Diktat konnte nicht erneut verarbeitet werden: \(error.localizedDescription)")
                self.refreshRecoverableDictations()
            }
        }
    }

    func copyRecoverableDictationTranscript(_ jobID: UUID) {
        guard let entry = transcriptHistory.first(where: { $0.id == jobID }) else {
            appendDiagnostic("Gesichertes Transkript für Diktat \(jobID.uuidString) ist nicht verfügbar.")
            return
        }
        copyHistoryEntry(entry)
    }

    func discardRecoverableDictation(_ jobID: UUID) {
        do {
            try dictationJobs.deleteHistoryJob(id: jobID)
            removeRecoverableDictation(jobID)
        } catch {
            appendDiagnostic("Diktat konnte nicht verworfen werden: \(error.localizedDescription)")
        }
    }

    func finishDictationAndPrepareForTermination() async {
        await dictationRuntime.finishDictationAndPrepareForTermination()
    }

    func saveDictationAndPrepareForTermination() async {
        sessionEntryController.cancelPendingRestoreStart()
        await dictationRuntime.saveDictationAndPrepareForTermination()
    }

    func toggleDictationModeFromShortcut() {
        guard streamingEnabled else {
            requestVoiceCapability(.liveText)
            return
        }
        streamingEnabled = false
        appendAudit("mode.toggle streamingEnabled=\(streamingEnabled)")
        appendDiagnostic("Live-Einfügen deaktiviert. Der Wechsel gilt ab dem nächsten Diktat.")
    }

    func revealAppDataFolder() {
        let folderURL = AppShellStoragePaths.appSupportDirectory()
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folderURL])
        appendAudit("storage.reveal path=\(folderURL.path)")
    }

    func addRemoteProvider(preset: AIRemoteProviderPreset) {
        aiProviderController.addRemoteProvider(preset: preset)
    }

    func removeSelectedRemoteProvider() {
        aiProviderController.removeSelectedRemoteProvider()
    }

    func updateSelectedRemoteProvider(_ update: (inout AIRemoteProviderConfiguration) -> Void) {
        aiProviderController.updateSelectedRemoteProvider(update)
    }

    func saveSelectedRemoteProviderAPIKey() {
        aiProviderController.saveSelectedRemoteProviderAPIKey()
    }

    func removeSelectedRemoteProviderAPIKey() {
        aiProviderController.removeSelectedRemoteProviderAPIKey()
    }

    func saveSelectedRemoteProvider() {
        aiProviderController.saveSelectedRemoteProvider()
    }

    func refreshSelectedRemoteProviderModels() {
        aiProviderController.refreshSelectedRemoteProviderModels()
    }

    func refreshAllRemoteProviderModels() {
        aiProviderController.refreshAllRemoteProviderModels()
    }

    func handleHoldShortcutPressed() {
        sessionEntryController.handleHoldShortcutPressed()
    }

    func handleHoldShortcutReleased() {
        sessionEntryController.handleHoldShortcutReleased()
    }

    func toggleTranscriptionFromUI() {
        sessionEntryController.toggleTranscriptionFromUI()
    }

    func toggleTranscriptionFromMenuBar() {
        sessionEntryController.toggleTranscriptionFromMenuBar()
    }

    func refreshVoiceModelCatalog() {
        speechModelController.refreshVoiceModelCatalog()
    }

    func installVoiceModel(_ descriptor: VoiceModelDescriptor) {
        speechModelController.installVoiceModel(descriptor)
    }

    func cancelVoiceModelInstallation(_ descriptor: VoiceModelDescriptor) {
        speechModelController.cancelVoiceModelInstallation(descriptor)
    }

    func removeVoiceModel(_ descriptor: VoiceModelDescriptor) {
        do {
            try dictationRuntime.releaseModelBeforeRemoval(modelID: descriptor.id)
            speechModelController.removeVoiceModel(descriptor)
        } catch {
            appendDiagnostic("Speech-Modell kann derzeit nicht entfernt werden: \(error.localizedDescription)")
        }
    }

    func retryUnusedNemoRuntimeCleanup() {
        speechModelController.retryUnusedNemoRuntimeCleanup()
    }

    func setSelectedVoiceModel(_ descriptor: VoiceModelDescriptor) {
        speechModelController.setSelectedVoiceModel(descriptor)
    }

    func assignSelectedVoiceModelToCurrentLanguage() {
        speechModelController.assignSelectedVoiceModelToCurrentLanguage()
    }

    func clearSelectedLanguageVoiceOverride() {
        speechModelController.clearSelectedLanguageVoiceOverride()
    }

    func isVoiceModelInstalled(_ descriptor: VoiceModelDescriptor) -> Bool {
        speechModelController.isVoiceModelInstalled(descriptor)
    }

    func isVoiceModelBusy(_ descriptor: VoiceModelDescriptor) -> Bool {
        speechModelController.isVoiceModelBusy(descriptor)
    }

    func voiceModelOperationState(for descriptor: VoiceModelDescriptor) -> VoiceModelOperationKind?
    {
        speechModelController.voiceModelOperationState(for: descriptor)
    }

    func canUseVoiceModel(_ descriptor: VoiceModelDescriptor, for language: DictationLanguage)
        -> Bool
    {
        speechModelController.canUseVoiceModel(descriptor, for: language)
    }

    func voiceLanguageOptions(for descriptor: VoiceModelDescriptor?) -> [DictationLanguage] {
        speechModelController.voiceLanguageOptions(for: descriptor)
    }

}
