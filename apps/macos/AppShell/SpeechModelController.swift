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

private let voiceModelProgressUpdateIntervalPercent = 5

struct SpeechModelRemovalOperations {
    let removeWhisperModel: @MainActor (VoiceModelDescriptor) async throws -> Void
    let removeNativeModel: @MainActor (VoiceModelDescriptor) async throws -> Void
    let refreshInstalledFileNames: @MainActor () async throws -> Set<String>
}

private struct SpeechModelSelectionSnapshot {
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
    @Published private(set) var voiceProviders: [VoiceProviderDescriptor]
    @Published private(set) var voiceModels: [VoiceModelDescriptor]
    @Published private(set) var installedVoiceModelFileNames: Set<String>
    let voiceModelOperationStore = VoiceModelOperationStore()

    private var voiceSelectionRevisionTracker = VoiceSelectionRevisionTracker()
    private var installationTasks: [String: Task<Void, Never>] = [:]
    private let voiceModelInstaller: VoiceModelInstaller
    private let removalOperations: SpeechModelRemovalOperations
    private let currentSelectedLanguage: () -> DictationLanguage
    private let setSelectedLanguage: (DictationLanguage) -> Void
    private let currentSelectedVoiceProviderID: () -> String
    private let setSelectedVoiceProviderID: (String) -> Void
    private let currentSelectedVoiceModelID: () -> String
    private let setSelectedVoiceModelID: (String) -> Void
    private let currentVoiceLanguageOverrides: () -> [VoiceLanguageOverride]
    private let setVoiceLanguageOverrides: ([VoiceLanguageOverride]) -> Void
    private let appendDiagnostic: (String) -> Void

    init(
        voiceModelInstaller: VoiceModelInstaller,
        removalOperations: SpeechModelRemovalOperations,
        currentSelectedLanguage: @escaping () -> DictationLanguage,
        setSelectedLanguage: @escaping (DictationLanguage) -> Void,
        currentSelectedVoiceProviderID: @escaping () -> String,
        setSelectedVoiceProviderID: @escaping (String) -> Void,
        currentSelectedVoiceModelID: @escaping () -> String,
        setSelectedVoiceModelID: @escaping (String) -> Void,
        currentVoiceLanguageOverrides: @escaping () -> [VoiceLanguageOverride],
        setVoiceLanguageOverrides: @escaping ([VoiceLanguageOverride]) -> Void,
        initialState: SpeechModelControllerInitialState,
        appendDiagnostic: @escaping (String) -> Void
    ) {
        self.voiceProviders = initialState.voiceProviders
        self.voiceModels = initialState.voiceModels
        self.installedVoiceModelFileNames = initialState.installedVoiceModelFileNames
        self.voiceModelInstaller = voiceModelInstaller
        self.removalOperations = removalOperations
        self.currentSelectedLanguage = currentSelectedLanguage
        self.setSelectedLanguage = setSelectedLanguage
        self.currentSelectedVoiceProviderID = currentSelectedVoiceProviderID
        self.setSelectedVoiceProviderID = setSelectedVoiceProviderID
        self.currentSelectedVoiceModelID = currentSelectedVoiceModelID
        self.setSelectedVoiceModelID = setSelectedVoiceModelID
        self.currentVoiceLanguageOverrides = currentVoiceLanguageOverrides
        self.setVoiceLanguageOverrides = setVoiceLanguageOverrides
        self.appendDiagnostic = appendDiagnostic
        voiceModelOperationStore.replaceStates(initialState.voiceModelOperationStates)
    }

    var voiceSelectionRevision: UInt64 {
        voiceSelectionRevisionTracker.current
    }

    func recordVoiceSelectionChange<Value: Equatable>(from oldValue: Value, to newValue: Value) {
        voiceSelectionRevisionTracker.recordChange(from: oldValue, to: newValue)
    }

    func isVoiceSelectionRevisionCurrent(_ revision: UInt64) -> Bool {
        voiceSelectionRevisionTracker.isCurrent(revision)
    }

    func refreshVoiceModelCatalog() {
        let providers = LocalVoiceModelCatalog.availableProviders(
            parakeetBinaryURL: VoiceModelInstaller.resolveNemoSpeechCLI())
        voiceProviders = providers
        voiceModels = LocalVoiceModelCatalog.availableModels(includeParakeet: true)

        Task { @MainActor [weak self] in
            guard let self else { return }
            var installedFiles: Set<String> = []
            do {
                installedFiles = try await self.voiceModelInstaller.installedVoiceModelFileNames()
                self.installedVoiceModelFileNames = installedFiles
            } catch {
                self.installedVoiceModelFileNames = []
                self.appendDiagnostic(
                    "Speech-Model-Katalog konnte nicht vollständig geladen werden: \(error.localizedDescription)"
                )
            }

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

            do {
                let installer = self.voiceModelInstaller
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
                let installedFileNames = try await installer.installedVoiceModelFileNames()
                self.installedVoiceModelFileNames = installedFileNames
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
        guard descriptor.providerID == VoiceProviderID.whisperCpp.rawValue
                || descriptor.providerID == VoiceProviderID.nvidiaParakeet.rawValue
                || descriptor.runtime == .fluidAudio else {
            appendDiagnostic("Dieser Speech-Anbieter ist lokal aktuell nicht entfernbar.")
            return
        }

        let previousInstalledFileNames = installedVoiceModelFileNames
        let previousSelection = SpeechModelSelectionSnapshot(
            providerID: currentSelectedVoiceProviderID(),
            modelID: currentSelectedVoiceModelID(),
            language: currentSelectedLanguage(),
            languageOverrides: currentVoiceLanguageOverrides())
        let localFileName = descriptor.localFileName

        setOperation(.removing, for: descriptor.id)
        var optimisticInstalledFileNames = previousInstalledFileNames
        if let localFileName {
            optimisticInstalledFileNames.remove(localFileName)
            installedVoiceModelFileNames = optimisticInstalledFileNames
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
            let installedFileNames = try await removalOperations.refreshInstalledFileNames()
            self.installedVoiceModelFileNames = installedFileNames
            setVoiceLanguageOverrides(
                currentVoiceLanguageOverrides().filter { $0.modelID != descriptor.id })
            sanitizeSpeechModelSelections()
            appendDiagnostic("Speech-Modell \(descriptor.displayName) wurde entfernt.")
        } catch {
            var refreshedInstalledFileNames: Set<String>?
            do {
                let actualFiles = try await removalOperations.refreshInstalledFileNames()
                installedVoiceModelFileNames = actualFiles
                refreshedInstalledFileNames = actualFiles
            } catch {
                installedVoiceModelFileNames = optimisticInstalledFileNames
            }

            clearOperation(for: descriptor.id)
            let failedModelIsConfirmedInstalled = localFileName.map { fileName in
                refreshedInstalledFileNames?.contains(fileName) == true
            } ?? false
            if failedModelIsConfirmedInstalled,
                isVoiceSelectionRevisionCurrent(optimisticSelectionRevision) {
                restoreSelection(previousSelection)
            }
            sanitizeSpeechModelSelections()
            appendDiagnostic(
                "Speech-Modell \(descriptor.displayName) konnte nicht entfernt werden: \(error.localizedDescription)"
            )
            return
        }
        clearOperation(for: descriptor.id)
    }

    private func restoreSelection(_ snapshot: SpeechModelSelectionSnapshot) {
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
            currentSelectedLanguage() != fixedLanguage {
            setSelectedLanguage(fixedLanguage)
        }
        if currentSelectedVoiceProviderID() != descriptor.providerID {
            setSelectedVoiceProviderID(descriptor.providerID)
        }
        if currentSelectedVoiceModelID() != descriptor.id {
            setSelectedVoiceModelID(descriptor.id)
        }
    }

    func assignSelectedVoiceModelToCurrentLanguage() {
        guard currentSelectedLanguage() != .auto, let descriptor = selectedVoiceModel else {
            return
        }
        var overrides = currentVoiceLanguageOverrides()
        overrides.removeAll { $0.languageCode == currentSelectedLanguage().rawValue }
        overrides.append(
            VoiceLanguageOverride(
                languageCode: currentSelectedLanguage().rawValue,
                modelID: descriptor.id
            )
        )
        setVoiceLanguageOverrides(overrides)
        sanitizeSpeechModelSelections()
        appendDiagnostic(
            "Für \(currentSelectedLanguage().displayName) wird jetzt standardmäßig \(descriptor.displayName) verwendet."
        )
    }

    func clearSelectedLanguageVoiceOverride() {
        guard currentSelectedLanguage() != .auto else { return }
        setVoiceLanguageOverrides(
            currentVoiceLanguageOverrides().filter {
                $0.languageCode != currentSelectedLanguage().rawValue
            }
        )
        sanitizeSpeechModelSelections()
        appendDiagnostic(
            "Sprachspezifisches Speech-Modell für \(currentSelectedLanguage().displayName) entfernt."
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

        if !isVoiceProviderAvailable(currentSelectedVoiceProviderID()) {
            if currentSelectedVoiceProviderID() != LocalVoiceModelCatalog.defaultProviderID {
                setSelectedVoiceProviderID(LocalVoiceModelCatalog.defaultProviderID)
            }
        }

        if let selectedVoiceModel,
            selectedVoiceModel.providerID != currentSelectedVoiceProviderID()
        {
            let fallbackModelID =
                voiceModels.first(where: {
                    $0.providerID == currentSelectedVoiceProviderID()
                })?.id
                ?? LocalVoiceModelCatalog.defaultModelID
            if currentSelectedVoiceModelID() != fallbackModelID {
                setSelectedVoiceModelID(fallbackModelID)
            }
        }

        if selectedVoiceModel == nil || selectedVoiceModel.map(isVoiceModelInstalled) == false {
            if let defaultModel = voiceModels.first(where: {
                $0.id == LocalVoiceModelCatalog.defaultModelID
            }) {
                if currentSelectedVoiceProviderID() != defaultModel.providerID {
                    setSelectedVoiceProviderID(defaultModel.providerID)
                }
                if currentSelectedVoiceModelID() != defaultModel.id {
                    setSelectedVoiceModelID(defaultModel.id)
                }
            } else if let providerFallback = voiceModels.first(where: {
                $0.providerID == currentSelectedVoiceProviderID()
            }) {
                if currentSelectedVoiceModelID() != providerFallback.id {
                    setSelectedVoiceModelID(providerFallback.id)
                }
            } else if let anyFallback = voiceModels.first {
                if currentSelectedVoiceProviderID() != anyFallback.providerID {
                    setSelectedVoiceProviderID(anyFallback.providerID)
                }
                if currentSelectedVoiceModelID() != anyFallback.id {
                    setSelectedVoiceModelID(anyFallback.id)
                }
            }
        }

        if let selectedVoiceModel {
            let availableLanguages = Set(
                voiceLanguageOptions(for: selectedVoiceModel).map(\.rawValue))
            let language = currentSelectedLanguage()
            let hasUsableOverride = currentVoiceLanguageOverrides().contains { entry in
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
            currentVoiceLanguageOverrides().filter { overrideEntry in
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

    private var selectedVoiceModel: VoiceModelDescriptor? {
        voiceModels.first(where: { $0.id == currentSelectedVoiceModelID() })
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
