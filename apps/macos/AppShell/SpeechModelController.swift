import ASRCore
import Combine
import Foundation

struct SpeechModelControllerInitialState {
    let voiceProviders: [VoiceProviderDescriptor]
    let voiceModels: [VoiceModelDescriptor]
    let installedVoiceModelFileNames: Set<String>
    let voiceModelOperationStates: [String: VoiceModelOperationKind]

    static func empty() -> SpeechModelControllerInitialState {
        SpeechModelControllerInitialState(
            voiceProviders: [],
            voiceModels: [],
            installedVoiceModelFileNames: [],
            voiceModelOperationStates: [:])
    }
}

struct SpeechModelSelectionSettingsSnapshot: Equatable {
    var selectedLanguage: DictationLanguage
    var selectedVoiceProviderID: String
    var selectedVoiceModelID: String
    var voiceLanguageOverrides: [VoiceLanguageOverride]
}

private let voiceModelProgressUpdateIntervalPercent = 5

struct SpeechModelRemovalOperations {
    let removeWhisperModel: @MainActor (VoiceModelDescriptor) async throws -> Void
    let removeNativeModel: @MainActor (VoiceModelDescriptor) async throws -> Void
    let refreshInstalledFileNames: @MainActor () async throws -> Set<String>
}

private enum SpeechModelCatalogRefreshResult {
    case refreshed(
        fileNames: Set<String>,
        startingFileNames: Set<String>,
        startingRevision: UInt64,
        startingMutationGenerations: [String: UInt64])
    case failed(firstError: Error, retryError: Error)
}

private struct SpeechModelSelectionRollbackSnapshot {
    let providerID: String
    let modelID: String
    let language: DictationLanguage
    let languageOverrides: [VoiceLanguageOverride]
}

func shouldPublishVoiceModelOperation(
    current: VoiceModelOperationKind?,
    proposed: VoiceModelOperationKind
) -> Bool {
    guard let current else { return true }

    guard case let (.installing(currentProgress), .installing(proposedProgress)) = (current, proposed)
    else {
        return current != proposed
    }

    guard currentProgress.phase == proposedProgress.phase,
        currentProgress.isIndeterminate == proposedProgress.isIndeterminate,
        (currentProgress.totalBytes == nil) == (proposedProgress.totalBytes == nil)
    else {
        return true
    }

    return proposedProgress.percentComplete >= currentProgress.percentComplete
        + voiceModelProgressUpdateIntervalPercent
        || proposedProgress.percentComplete < currentProgress.percentComplete
        || proposedProgress.percentComplete == 100
}

@MainActor
final class SpeechModelController: ObservableObject {
    @Published private(set) var selectionSettings: SpeechModelSelectionSettingsSnapshot
    @Published private(set) var voiceProviders: [VoiceProviderDescriptor]
    @Published private(set) var voiceModels: [VoiceModelDescriptor]
    @Published private(set) var installedVoiceModelFileNames: Set<String>
    let voiceModelOperationStore = VoiceModelOperationStore()

    private var voiceSelectionRevisionTracker = VoiceSelectionRevisionTracker()
    private var installedVoiceModelFileNamesRevision: UInt64 = 0
    private var installedFileNameMutationGenerations: [String: UInt64] = [:]
    private var installationTasks: [String: Task<Void, Never>] = [:]
    private let voiceModelInstaller: VoiceModelInstaller
    private let removalOperations: SpeechModelRemovalOperations
    private let preferencesStore: MacAppPreferencesStore
    private let appendDiagnostic: (String) -> Void

    init(
        voiceModelInstaller: VoiceModelInstaller,
        removalOperations: SpeechModelRemovalOperations,
        initialSelectionSettings: SpeechModelSelectionSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore,
        initialState: SpeechModelControllerInitialState,
        appendDiagnostic: @escaping (String) -> Void
    ) {
        self.selectionSettings = initialSelectionSettings
        self.voiceProviders = initialState.voiceProviders
        self.voiceModels = initialState.voiceModels
        self.installedVoiceModelFileNames = initialState.installedVoiceModelFileNames
        self.voiceModelInstaller = voiceModelInstaller
        self.removalOperations = removalOperations
        self.preferencesStore = preferencesStore
        self.appendDiagnostic = appendDiagnostic
        voiceModelOperationStore.replaceStates(initialState.voiceModelOperationStates)
    }

    var voiceSelectionRevision: UInt64 {
        voiceSelectionRevisionTracker.current
    }

    var selectedVoiceModel: VoiceModelDescriptor? {
        voiceModels.first(where: { $0.id == selectionSettings.selectedVoiceModelID })
    }

    var activeVoiceModel: VoiceModelDescriptor? {
        VoiceModelCapabilityPolicy().effectiveModel(
            for: selectionSettings.selectedLanguage,
            selectedModelID: selectionSettings.selectedVoiceModelID,
            overrides: selectionSettings.voiceLanguageOverrides,
            catalog: voiceModels,
            installedFiles: installedVoiceModelFileNames)
    }

    func supportsCapability(_ choice: VoiceModelCapabilityChoice) -> Bool {
        let selectableInstalledModelIDs = Set(voiceModels.filter(isVoiceModelInstalled).map(\.id))
        return VoiceModelCapabilityPolicy().supports(
            choice,
            currentLanguage: selectionSettings.selectedLanguage,
            selectedModelID: selectionSettings.selectedVoiceModelID,
            overrides: selectionSettings.voiceLanguageOverrides,
            catalog: voiceModels,
            installedFiles: installedVoiceModelFileNames,
            selectableInstalledModelIDs: selectableInstalledModelIDs,
            availableProviderIDs: Set(voiceProviders.filter(\.isAvailable).map(\.id)))
    }

    var selectedVoiceModelSupportsTranslation: Bool {
        activeVoiceModel?.supportsTranslationToEnglish ?? false
    }

    var selectedVoiceModelSupportsLiveTranscription: Bool {
        activeVoiceModel?.supportsLiveTranscription ?? false
    }

    var speechTranslationAvailable: Bool {
        selectedVoiceModelSupportsTranslation
    }

    var speechTranslationUnavailableReason: String? {
        guard !speechTranslationAvailable else { return nil }
        guard let activeVoiceModel else { return "Kein Speech-Modell ausgewählt." }
        return "\(activeVoiceModel.displayName) unterstützt keine lokale Übersetzung nach Englisch."
    }

    var selectedVoiceModelLanguageOptions: [DictationLanguage] {
        guard let model = activeVoiceModel ?? selectedVoiceModel else {
            return [.auto] + DictationLanguage.allCases.filter { $0 != .auto }
        }
        let supported = VoiceModelCapabilityPolicy().supportedLanguages(for: model)
        return supported.filter { $0 == .auto } + supported.filter { $0 != .auto }
    }

    var selectedVoiceModelLanguageHintText: String? {
        guard let selectedVoiceModel, let languageCode = selectedVoiceModel.languageCode else {
            return nil
        }
        let languageName =
            DictationLanguage(rawValue: languageCode)?.displayName ?? languageCode.uppercased()
        return
            "Dieses Modell ist auf \(languageName) festgelegt. Andere Sprachen erfordern einen Modellwechsel."
    }

    var selectedLanguageVoiceOverride: VoiceLanguageOverride? {
        guard selectionSettings.selectedLanguage != .auto else { return nil }
        return selectionSettings.voiceLanguageOverrides.first {
            $0.languageCode == selectionSettings.selectedLanguage.rawValue
        }
    }

    func setSelectedLanguage(_ language: DictationLanguage) {
        let previous = selectionSettings.selectedLanguage
        guard previous != language else { return }
        selectionSettings.selectedLanguage = language
        voiceSelectionRevisionTracker.recordChange(from: previous, to: language)
        preferencesStore.save(language.rawValue, forKey: MacAppPreferencesStore.Keys.selectedLanguage)
        sanitizeSpeechModelSelections()
    }

    func setSelectedVoiceProviderID(_ providerID: String) {
        let previous = selectionSettings.selectedVoiceProviderID
        guard previous != providerID else { return }
        selectionSettings.selectedVoiceProviderID = providerID
        voiceSelectionRevisionTracker.recordChange(from: previous, to: providerID)
        preferencesStore.save(providerID, forKey: MacAppPreferencesStore.Keys.selectedVoiceProviderID)
        sanitizeSpeechModelSelections()
    }

    func setSelectedVoiceModelID(_ modelID: String) {
        let previous = selectionSettings.selectedVoiceModelID
        guard previous != modelID else { return }
        selectionSettings.selectedVoiceModelID = modelID
        voiceSelectionRevisionTracker.recordChange(from: previous, to: modelID)
        preferencesStore.save(modelID, forKey: MacAppPreferencesStore.Keys.selectedVoiceModelID)
        sanitizeSpeechModelSelections()
    }

    func setVoiceLanguageOverrides(_ overrides: [VoiceLanguageOverride]) {
        let previous = selectionSettings.voiceLanguageOverrides
        guard previous != overrides else { return }
        selectionSettings.voiceLanguageOverrides = overrides
        voiceSelectionRevisionTracker.recordChange(from: previous, to: overrides)
        preferencesStore.saveVoiceLanguageOverrides(overrides)
    }

    func isVoiceSelectionRevisionCurrent(_ revision: UInt64) -> Bool {
        voiceSelectionRevisionTracker.isCurrent(revision)
    }

    @discardableResult
    func refreshVoiceModelCatalog() -> Task<Void, Never> {
        let providers = LocalVoiceModelCatalog.availableProviders(
            parakeetBinaryURL: VoiceModelInstaller.resolveNemoSpeechCLI())
        voiceProviders = providers
        voiceModels = LocalVoiceModelCatalog.availableModels(includeParakeet: true)

        return Task { @MainActor [weak self] in
            guard let self else { return }
            let startingFileNames = self.installedVoiceModelFileNames
            let startingRevision = self.installedVoiceModelFileNamesRevision
            let startingMutationGenerations = self.installedFileNameMutationGenerations
            var installedFiles = self.installedVoiceModelFileNames
            do {
                installedFiles = try await self.removalOperations.refreshInstalledFileNames()
                self.applyRefreshedInstalledFileNames(
                    installedFiles,
                    startingFileNames: startingFileNames,
                    startingRevision: startingRevision,
                    startingMutationGenerations: startingMutationGenerations)
                installedFiles = self.installedVoiceModelFileNames
            } catch {
                self.appendDiagnostic(
                    "Speech-Model-Katalog konnte nicht vollständig geladen werden: \(error.localizedDescription)"
                )
            }

            installedFiles = self.installedVoiceModelFileNames
            self.sanitizeSpeechModelSelections()
            self.voiceModels = LocalVoiceModelCatalog.availableModels(includeParakeet: true)
            self.reportLegacyInstalledModelsIfNeeded(installedFiles: installedFiles)
        }
    }

    private func reportLegacyInstalledModelsIfNeeded(installedFiles: Set<String>) {
        let reportedKey = "wispr.speech.legacyModelDiagnostics"
        var reported = Set(UserDefaults.standard.stringArray(forKey: reportedKey) ?? [])
        let downloadableModels = LocalVoiceModelCatalog.availableModels(includeParakeet: true)
            .filter { $0.installState == .downloadable && $0.id != LocalVoiceModelCatalog.defaultModelID }

        for descriptor in downloadableModels {
            guard let localFileName = descriptor.localFileName,
                installedFiles.contains(localFileName),
                !reported.contains(descriptor.id)
            else { continue }
            appendDiagnostic(
                "Speech model from a previous version found on disk: \(descriptor.displayName)."
            )
            reported.insert(descriptor.id)
        }

        UserDefaults.standard.set(Array(reported), forKey: reportedKey)
    }

    func installVoiceModel(_ descriptor: VoiceModelDescriptor) {
        startVoiceModelInstallation(descriptor) { [weak self] in
            self?.sanitizeSpeechModelSelections()
        }
    }

    func installVoiceModelForCapability(
        _ descriptor: VoiceModelDescriptor,
        onInstalled: @escaping @MainActor () -> Void
    ) {
        startVoiceModelInstallation(descriptor, onInstalled: onInstalled)
    }

    private func startVoiceModelInstallation(
        _ descriptor: VoiceModelDescriptor,
        onInstalled: @escaping @MainActor () -> Void
    ) {
        guard !AppUninstaller.isBusy else { return }
        guard voiceModelOperationState(for: descriptor) == nil else { return }
        guard descriptor.providerID == VoiceProviderID.whisperCpp.rawValue
                || descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue
                || descriptor.runtime == .fluidAudio else {
            appendDiagnostic("Dieser Speech-Anbieter ist lokal aktuell nicht installierbar.")
            return
        }

        setOperation(
            .installing(VoiceModelInstallProgress(phase: .preparing, fractionCompleted: 0)),
            for: descriptor.id)
        appendDiagnostic("Installiere Speech-Modell \(descriptor.displayName)...")

        let installationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.installationTasks.removeValue(forKey: descriptor.id)
                self.clearOperation(for: descriptor.id)
            }

            let installer = self.voiceModelInstaller
            do {
                let progressHandler: @Sendable (VoiceModelInstallProgress) -> Void = { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.setOperation(.installing(progress), for: descriptor.id)
                    }
                }
                if descriptor.runtime == .fluidAudio {
                    _ = try await installer.installNativeModel(descriptor, progressHandler: progressHandler)
                } else {
                    _ = try await installer.install(descriptor, progressHandler: progressHandler)
                }
                let startingFileNames = self.installedVoiceModelFileNames
                let startingRevision = self.installedVoiceModelFileNamesRevision
                let startingMutationGenerations = self.installedFileNameMutationGenerations
                let refreshedFileNames = try await self.removalOperations.refreshInstalledFileNames()
                self.applyRefreshedInstalledFileNames(
                    refreshedFileNames,
                    startingFileNames: startingFileNames,
                    startingRevision: startingRevision,
                    startingMutationGenerations: startingMutationGenerations)
                self.voiceProviders = LocalVoiceModelCatalog.availableProviders(
                    parakeetBinaryURL: VoiceModelInstaller.resolveNemoSpeechCLI())
                self.clearOperation(for: descriptor.id)
                onInstalled()
                self.appendDiagnostic("Speech-Modell \(descriptor.displayName) wurde installiert.")
            } catch {
                if error is CancellationError || Task.isCancelled {
                    self.appendDiagnostic("Download von \(descriptor.displayName) abgebrochen; temporäre Dateien wurden bereinigt.")
                } else {
                    self.appendDiagnostic(
                        "Speech-Modell \(descriptor.displayName) konnte nicht installiert werden: \(error.localizedDescription)"
                    )
                }
            }
        }
        installationTasks[descriptor.id] = installationTask
    }

    func cancelVoiceModelInstallation(_ descriptor: VoiceModelDescriptor) {
        guard let task = installationTasks[descriptor.id] else { return }
        appendDiagnostic("Breche Download von \(descriptor.displayName) ab …")
        task.cancel()
    }

    func removeVoiceModel(_ descriptor: VoiceModelDescriptor) async {
        guard !AppUninstaller.isBusy else { return }
        guard descriptor.providerID == VoiceProviderID.whisperCpp.rawValue
                || descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue
                || descriptor.runtime == .fluidAudio else {
            appendDiagnostic("Dieser Speech-Anbieter ist lokal aktuell nicht entfernbar.")
            return
        }

        let previousInstalledFileNames = installedVoiceModelFileNames
        let previousSelection = SpeechModelSelectionRollbackSnapshot(
            providerID: selectionSettings.selectedVoiceProviderID,
            modelID: selectionSettings.selectedVoiceModelID,
            language: selectionSettings.selectedLanguage,
            languageOverrides: selectionSettings.voiceLanguageOverrides)
        let localFileName = descriptor.localFileName

        setOperation(.removing, for: descriptor.id)
        var optimisticInstalledFileNames = previousInstalledFileNames
        if let localFileName {
            optimisticInstalledFileNames.remove(localFileName)
            setInstalledVoiceModelFileNames(optimisticInstalledFileNames)
        }
        sanitizeSpeechModelSelections()
        let optimisticSelectionRevision = voiceSelectionRevision
        appendDiagnostic("Entferne Speech-Modell \(descriptor.displayName)...")

        do {
            if descriptor.runtime == .fluidAudio {
                try await removalOperations.removeNativeModel(descriptor)
            } else {
                try await removalOperations.removeWhisperModel(descriptor)
            }
        } catch {
            let removalError = error
            let refreshResult = await refreshInstalledFileNamesWithRetry()
            if case let .refreshed(
                actualFiles,
                startingFileNames,
                startingRevision,
                startingMutationGenerations) = refreshResult {
                applyRefreshedInstalledFileNames(
                    actualFiles,
                    startingFileNames: startingFileNames,
                    startingRevision: startingRevision,
                    startingMutationGenerations: startingMutationGenerations)
            } else {
                // Keep the model unavailable while its actual state cannot be confirmed.
                removeInstalledFileName(localFileName)
            }

            clearOperation(for: descriptor.id)
            let failedModelIsConfirmedInstalled: Bool
            if case .refreshed = refreshResult, let localFileName {
                failedModelIsConfirmedInstalled = installedVoiceModelFileNames.contains(localFileName)
            } else {
                failedModelIsConfirmedInstalled = false
            }
            if failedModelIsConfirmedInstalled,
                isVoiceSelectionRevisionCurrent(optimisticSelectionRevision) {
                restoreSelection(previousSelection)
            }
            sanitizeSpeechModelSelections()
            switch refreshResult {
            case .refreshed:
                appendDiagnostic(
                    "Speech-Modell \(descriptor.displayName) konnte nicht entfernt werden: \(removalError.localizedDescription)"
                )
            case let .failed(firstError, retryError):
                appendDiagnostic(
                    "Speech-Modell \(descriptor.displayName) konnte nicht entfernt werden: \(removalError.localizedDescription). Der installierte Zustand konnte auch nach erneutem Katalog-Refresh nicht bestätigt werden (erster Fehler: \(firstError.localizedDescription); Wiederholung: \(retryError.localizedDescription))."
                )
            }
            return
        }

        // Successful removal confirms absence of the removed file even if catalog refresh fails.
        removeInstalledFileName(localFileName)
        setVoiceLanguageOverrides(
            selectionSettings.voiceLanguageOverrides.filter { $0.modelID != descriptor.id })
        sanitizeSpeechModelSelections()

        let refreshResult = await refreshInstalledFileNamesWithRetry()
        switch refreshResult {
        case let .refreshed(
            installedFileNames,
            startingFileNames,
            startingRevision,
            startingMutationGenerations):
            let confirmedInstalledFileNames = localFileName.map {
                installedFileNames.subtracting([$0])
            } ?? installedFileNames
            applyRefreshedInstalledFileNames(
                confirmedInstalledFileNames,
                startingFileNames: startingFileNames,
                startingRevision: startingRevision,
                startingMutationGenerations: startingMutationGenerations)
            setVoiceLanguageOverrides(
                selectionSettings.voiceLanguageOverrides.filter { $0.modelID != descriptor.id })
            sanitizeSpeechModelSelections()
            appendDiagnostic("Speech-Modell \(descriptor.displayName) wurde entfernt.")
        case let .failed(firstError, retryError):
            appendDiagnostic(
                "Speech-Modell \(descriptor.displayName) wurde entfernt, aber der installierte Modellkatalog konnte auch nach erneutem Refresh nicht aktualisiert werden (erster Fehler: \(firstError.localizedDescription); Wiederholung: \(retryError.localizedDescription))."
            )
        }
        clearOperation(for: descriptor.id)
    }

    private func refreshInstalledFileNamesWithRetry() async -> SpeechModelCatalogRefreshResult {
        let startingFileNames = installedVoiceModelFileNames
        let startingRevision = installedVoiceModelFileNamesRevision
        let startingMutationGenerations = installedFileNameMutationGenerations
        do {
            return .refreshed(
                fileNames: try await removalOperations.refreshInstalledFileNames(),
                startingFileNames: startingFileNames,
                startingRevision: startingRevision,
                startingMutationGenerations: startingMutationGenerations)
        } catch {
            let firstError = error
            do {
                return .refreshed(
                    fileNames: try await removalOperations.refreshInstalledFileNames(),
                    startingFileNames: startingFileNames,
                    startingRevision: startingRevision,
                    startingMutationGenerations: startingMutationGenerations)
            } catch {
                return .failed(firstError: firstError, retryError: error)
            }
        }
    }

    private func applyRefreshedInstalledFileNames(
        _ refreshedFileNames: Set<String>,
        startingFileNames: Set<String>,
        startingRevision: UInt64,
        startingMutationGenerations: [String: UInt64]
    ) {
        guard installedVoiceModelFileNamesRevision != startingRevision else {
            setInstalledVoiceModelFileNames(refreshedFileNames)
            return
        }

        let fileNamesAddedDuringRefresh = installedVoiceModelFileNames.subtracting(startingFileNames)
        let fileNamesRemovedDuringRefresh = startingFileNames.subtracting(installedVoiceModelFileNames)
        var mergedFileNames = refreshedFileNames
            .union(fileNamesAddedDuringRefresh)
            .subtracting(fileNamesRemovedDuringRefresh)
        let mutatedFileNames = Set(startingMutationGenerations.keys)
            .union(installedFileNameMutationGenerations.keys)
            .filter {
                startingMutationGenerations[$0] != installedFileNameMutationGenerations[$0]
            }
        for fileName in mutatedFileNames {
            if installedVoiceModelFileNames.contains(fileName) {
                mergedFileNames.insert(fileName)
            } else {
                mergedFileNames.remove(fileName)
            }
        }
        setInstalledVoiceModelFileNames(mergedFileNames)
    }

    private func removeInstalledFileName(_ fileName: String?) {
        guard let fileName else { return }
        recordInstalledFileNameMutation(fileName)
        var currentFileNames = installedVoiceModelFileNames
        currentFileNames.remove(fileName)
        setInstalledVoiceModelFileNames(currentFileNames)
    }

    private func recordInstalledFileNameMutation(_ fileName: String) {
        installedFileNameMutationGenerations[fileName, default: 0] &+= 1
        installedVoiceModelFileNamesRevision &+= 1
    }

    private func setInstalledVoiceModelFileNames(_ fileNames: Set<String>) {
        installedVoiceModelFileNames = fileNames
        installedVoiceModelFileNamesRevision &+= 1
    }

    private func restoreSelection(_ snapshot: SpeechModelSelectionRollbackSnapshot) {
        setSelectedVoiceProviderID(snapshot.providerID)
        setSelectedVoiceModelID(snapshot.modelID)
        setSelectedLanguage(snapshot.language)
        setVoiceLanguageOverrides(snapshot.languageOverrides)
    }

    func retryUnusedNemoRuntimeCleanup() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.voiceModelInstaller.cleanupUnusedNemoRuntime()
                self.refreshVoiceModelCatalog()
                self.appendDiagnostic("Nicht mehr benötigte Cortexa-NeMo-Runtime wurde bereinigt.")
            } catch {
                self.appendDiagnostic("NeMo-Runtime-Bereinigung fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }

    func setSelectedVoiceModel(_ descriptor: VoiceModelDescriptor) {
        guard isVoiceModelInstalled(descriptor), isVoiceProviderAvailable(descriptor.providerID) else {
            appendDiagnostic(
                "Speech-Modell \(descriptor.displayName) ist nicht installiert oder sein lokales Backend ist nicht verfügbar."
            )
            return
        }
        if descriptor.runtime == .fluidAudio,
            let languageCode = descriptor.languageCode,
            let fixedLanguage = DictationLanguage(rawValue: languageCode),
            selectionSettings.selectedLanguage != fixedLanguage {
            setSelectedLanguage(fixedLanguage)
        }
        if selectionSettings.selectedVoiceProviderID != descriptor.providerID {
            setSelectedVoiceProviderID(descriptor.providerID)
        }
        if selectionSettings.selectedVoiceModelID != descriptor.id {
            setSelectedVoiceModelID(descriptor.id)
        }
    }

    func assignSelectedVoiceModelToCurrentLanguage() {
        guard selectionSettings.selectedLanguage != .auto, let descriptor = selectedVoiceModel else {
            return
        }
        var overrides = selectionSettings.voiceLanguageOverrides
        overrides.removeAll { $0.languageCode == selectionSettings.selectedLanguage.rawValue }
        overrides.append(
            VoiceLanguageOverride(
                languageCode: selectionSettings.selectedLanguage.rawValue,
                modelID: descriptor.id
            )
        )
        setVoiceLanguageOverrides(overrides)
        sanitizeSpeechModelSelections()
        appendDiagnostic(
            "Für \(selectionSettings.selectedLanguage.displayName) wird jetzt standardmäßig \(descriptor.displayName) verwendet."
        )
    }

    func clearSelectedLanguageVoiceOverride() {
        guard selectionSettings.selectedLanguage != .auto else { return }
        setVoiceLanguageOverrides(
            selectionSettings.voiceLanguageOverrides.filter {
                $0.languageCode != selectionSettings.selectedLanguage.rawValue
            }
        )
        sanitizeSpeechModelSelections()
        appendDiagnostic(
            "Sprachspezifisches Speech-Modell für \(selectionSettings.selectedLanguage.displayName) entfernt."
        )
    }

    func voiceModelOperationState(for descriptor: VoiceModelDescriptor) -> VoiceModelOperationKind?
    {
        voiceModelOperationStore.states[descriptor.id]
    }

    func isVoiceModelInstalled(_ descriptor: VoiceModelDescriptor) -> Bool {
        if case .removing = voiceModelOperationState(for: descriptor) {
            return false
        }
        if case .installing = voiceModelOperationState(for: descriptor) {
            return false
        }

        guard let localFileName = descriptor.localFileName else { return false }
        return installedVoiceModelFileNames.contains(localFileName)
    }

    func isVoiceModelBusy(_ descriptor: VoiceModelDescriptor) -> Bool {
        voiceModelOperationState(for: descriptor) != nil
    }

    func canUseVoiceModel(_ descriptor: VoiceModelDescriptor, for language: DictationLanguage)
        -> Bool
    {
        guard descriptor.providerID == VoiceProviderID.whisperCpp.rawValue
                || descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue
                || descriptor.runtime == .fluidAudio else { return false }
        guard isVoiceProviderAvailable(descriptor.providerID) else { return false }
        if !isVoiceModelInstalled(descriptor) {
            return false
        }
        return VoiceModelCapabilityPolicy().supports(language: language, model: descriptor)
    }

    func voiceLanguageOptions(for descriptor: VoiceModelDescriptor?) -> [DictationLanguage] {
        guard let descriptor else {
            return Self.autoFirstLanguageOptions(DictationLanguage.allCases)
        }
        var options = DictationLanguage.allCases.filter { language in
            VoiceModelCapabilityPolicy().supports(language: language, model: descriptor)
        }
        if options.isEmpty, let fixedCode = descriptor.languageCode,
            let fixedLanguage = DictationLanguage(rawValue: fixedCode) {
            options = [fixedLanguage]
        }
        return Self.autoFirstLanguageOptions(options)
    }

    static func autoFirstLanguageOptions(_ options: [DictationLanguage]) -> [DictationLanguage] {
        guard options.contains(.auto) else { return options }
        return [.auto] + options.filter { $0 != .auto }
    }

    func sanitizeSpeechModelSelections() {
        if voiceProviders.isEmpty {
            voiceProviders = LocalVoiceModelCatalog.availableProviders(
                parakeetBinaryURL: VoiceModelInstaller.resolveNemoSpeechCLI())
        }
        if voiceModels.isEmpty {
            voiceModels = LocalVoiceModelCatalog.availableModels(includeParakeet: true)
        }

        if !isVoiceProviderAvailable(selectionSettings.selectedVoiceProviderID) {
            if selectionSettings.selectedVoiceProviderID != LocalVoiceModelCatalog.defaultProviderID {
                setSelectedVoiceProviderID(LocalVoiceModelCatalog.defaultProviderID)
            }
        }

        if let selectedVoiceModel,
            selectedVoiceModel.providerID != selectionSettings.selectedVoiceProviderID
        {
            let fallbackModelID =
                voiceModels.first(where: {
                    $0.providerID == selectionSettings.selectedVoiceProviderID
                })?.id
                ?? LocalVoiceModelCatalog.defaultModelID
            if selectionSettings.selectedVoiceModelID != fallbackModelID {
                setSelectedVoiceModelID(fallbackModelID)
            }
        }

        if selectedVoiceModel == nil || selectedVoiceModel.map(isVoiceModelInstalled) == false {
            if let defaultModel = voiceModels.first(where: {
                $0.id == LocalVoiceModelCatalog.defaultModelID
            }) {
                if selectionSettings.selectedVoiceProviderID != defaultModel.providerID {
                    setSelectedVoiceProviderID(defaultModel.providerID)
                }
                if selectionSettings.selectedVoiceModelID != defaultModel.id {
                    setSelectedVoiceModelID(defaultModel.id)
                }
            } else if let providerFallback = voiceModels.first(where: {
                $0.providerID == selectionSettings.selectedVoiceProviderID
            }) {
                if selectionSettings.selectedVoiceModelID != providerFallback.id {
                    setSelectedVoiceModelID(providerFallback.id)
                }
            } else if let anyFallback = voiceModels.first {
                if selectionSettings.selectedVoiceProviderID != anyFallback.providerID {
                    setSelectedVoiceProviderID(anyFallback.providerID)
                }
                if selectionSettings.selectedVoiceModelID != anyFallback.id {
                    setSelectedVoiceModelID(anyFallback.id)
                }
            }
        }

        if let selectedVoiceModel {
            let availableLanguages = Set(
                voiceLanguageOptions(for: selectedVoiceModel).map(\.rawValue))
            let language = selectionSettings.selectedLanguage
            let hasUsableOverride = selectionSettings.voiceLanguageOverrides.contains { entry in
                guard entry.languageCode == language.rawValue,
                    let model = voiceModels.first(where: { $0.id == entry.modelID })
                else { return false }
                return canUseVoiceModel(model, for: language)
            }
            if selectedVoiceModel.runtime != .fluidAudio,
                !availableLanguages.contains(language.rawValue) && !hasUsableOverride {
                setSelectedLanguage(voiceLanguageOptions(for: selectedVoiceModel).first ?? .english)
            }
        }

        setVoiceLanguageOverrides(
            selectionSettings.voiceLanguageOverrides.filter { overrideEntry in
                guard
                    let descriptor = voiceModels.first(where: {
                        $0.id == overrideEntry.modelID
                    })
                else {
                    return false
                }
                let language = DictationLanguage(rawValue: overrideEntry.languageCode) ?? .auto
                return canUseVoiceModel(descriptor, for: language)
            }
        )

    }

    private func isVoiceProviderAvailable(_ providerID: String) -> Bool {
        voiceProviders.contains(where: { $0.id == providerID && $0.isAvailable })
    }

    private func setOperation(_ operation: VoiceModelOperationKind, for modelID: String) {
        var states = voiceModelOperationStore.states
        guard shouldPublishVoiceModelOperation(current: states[modelID], proposed: operation) else {
            return
        }
        states[modelID] = operation
        voiceModelOperationStore.replaceStates(states)
    }

    private func clearOperation(for modelID: String) {
        var states = voiceModelOperationStore.states
        states.removeValue(forKey: modelID)
        voiceModelOperationStore.replaceStates(states)
    }
}
