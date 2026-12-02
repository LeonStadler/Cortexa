import AIProcessingCore
import Combine
import Foundation

struct AIProviderControllerInitialSettings {
    let remoteProviders: [AIRemoteProviderConfiguration]
    let selectedRemoteProviderID: String?
}

@MainActor
final class AIProviderController: ObservableObject {
    @Published private(set) var remoteProviders: [AIRemoteProviderConfiguration]
    @Published private(set) var selectedRemoteProviderID: String?
    @Published private(set) var aiModels: [AIModelDescriptor] = []

    private let aiRemoteProviderSecretStore: AIRemoteProviderSecretStoring
    private let dictationRuntime: DictationRuntimeControlling
    private let currentRemoteProviderAPIKeyDraft: () -> String
    private let setRemoteProviderAPIKeyDraft: (String) -> Void
    private let currentSelectedAIModelID: () -> String?
    private let setSelectedAIModelID: (String?) -> Void
    private let currentAIProcessingEnabled: () -> Bool
    private let setAIProcessingEnabled: (Bool) -> Void
    private let persistRemoteProviders: ([AIRemoteProviderConfiguration]) -> Void
    private let persistSelectedRemoteProviderID: (String?) -> Void
    private let appendDiagnostic: (String) -> Void
    private let appendAudit: (String) -> Void

    private var aiProcessingService = AIProcessingService()
    private var modelRefreshTasks: [String: Task<Void, Never>] = [:]
    private var isSynchronizingModelSelection = false

    init(
        aiRemoteProviderSecretStore: AIRemoteProviderSecretStoring,
        dictationRuntime: DictationRuntimeControlling,
        remoteProviders: [AIRemoteProviderConfiguration],
        selectedRemoteProviderID: String?,
        currentRemoteProviderAPIKeyDraft: @escaping () -> String,
        setRemoteProviderAPIKeyDraft: @escaping (String) -> Void,
        currentSelectedAIModelID: @escaping () -> String?,
        setSelectedAIModelID: @escaping (String?) -> Void,
        currentAIProcessingEnabled: @escaping () -> Bool,
        setAIProcessingEnabled: @escaping (Bool) -> Void,
        persistRemoteProviders: @escaping ([AIRemoteProviderConfiguration]) -> Void,
        persistSelectedRemoteProviderID: @escaping (String?) -> Void,
        appendDiagnostic: @escaping (String) -> Void,
        appendAudit: @escaping (String) -> Void
    ) {
        self.remoteProviders = remoteProviders
        self.selectedRemoteProviderID = selectedRemoteProviderID
        self.aiRemoteProviderSecretStore = aiRemoteProviderSecretStore
        self.dictationRuntime = dictationRuntime
        self.currentRemoteProviderAPIKeyDraft = currentRemoteProviderAPIKeyDraft
        self.setRemoteProviderAPIKeyDraft = setRemoteProviderAPIKeyDraft
        self.currentSelectedAIModelID = currentSelectedAIModelID
        self.setSelectedAIModelID = setSelectedAIModelID
        self.currentAIProcessingEnabled = currentAIProcessingEnabled
        self.setAIProcessingEnabled = setAIProcessingEnabled
        self.persistRemoteProviders = persistRemoteProviders
        self.persistSelectedRemoteProviderID = persistSelectedRemoteProviderID
        self.appendDiagnostic = appendDiagnostic
        self.appendAudit = appendAudit
    }

    func selectRemoteProvider(id: String?) {
        selectedRemoteProviderID = id
        persistSelectedRemoteProviderID(id)
        setRemoteProviderAPIKeyDraft("")
    }

    func selectedAIModelDidChange() {
        guard !isSynchronizingModelSelection else { return }
        rebuildAIProcessingStack(reason: "model-selection")
    }

    func addRemoteProvider(preset: AIRemoteProviderPreset) {
        let providers = remoteProviders
        if let existing = providers.first(where: { $0.preset == preset }) {
            selectRemoteProvider(id: existing.id)
            appendDiagnostic(
                "Anbieter \(existing.displayName) ist bereits in der Liste — Auswahl übernommen.")
            return
        }

        var provider = AIRemoteProviderConfiguration.template(
            for: preset,
            appTitle: "Cortexa",
            appReferer: Bundle.main.bundleURL.absoluteString
        )
        if preset == .customOpenAICompatible {
            provider.displayName = "Custom API"
        }
        updateRemoteProviders(providers + [provider], reason: "remote-providers-updated")
        selectRemoteProvider(id: provider.id)
        if provider.requiresAPIKey {
            appendDiagnostic(
                "\(provider.displayName) wurde als API-Anbieter hinzugefügt und startet deaktiviert. Hinterlege jetzt den API-Key, speichere die Konfiguration und aktiviere den Anbieter danach bewusst."
            )
        } else {
            appendDiagnostic(
                "\(provider.displayName) wurde als API-Anbieter hinzugefügt und startet deaktiviert. Speichere die Konfiguration und aktiviere den Anbieter danach bewusst."
            )
        }
    }

    func removeSelectedRemoteProvider() {
        guard let selectedRemoteProviderID else { return }
        aiRemoteProviderSecretStore.removeAPIKey(providerID: selectedRemoteProviderID)
        let remainingProviders = remoteProviders.filter { $0.id != selectedRemoteProviderID }
        updateRemoteProviders(remainingProviders, reason: "remote-provider-removed")
        selectRemoteProvider(id: remainingProviders.first?.id)
    }

    func updateSelectedRemoteProvider(_ update: (inout AIRemoteProviderConfiguration) -> Void) {
        guard let selectedRemoteProviderID else { return }
        updateRemoteProvider(id: selectedRemoteProviderID, update)
    }

    func saveSelectedRemoteProviderAPIKey() {
        guard let selectedRemoteProviderID else { return }
        let trimmed = currentRemoteProviderAPIKeyDraft().trimmingCharacters(
            in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            appendDiagnostic("Kein neuer API-Key eingegeben; ein gespeicherter Schlüssel bleibt unverändert.")
            return
        }

        do {
            try aiRemoteProviderSecretStore.saveAPIKey(trimmed, providerID: selectedRemoteProviderID)
            setRemoteProviderAPIKeyDraft("")
            appendDiagnostic("API-Key für den gewählten Anbieter im Keychain gespeichert.")
        } catch {
            appendDiagnostic(
                "API-Key konnte nicht gespeichert werden: \(error.localizedDescription)")
            return
        }
        rebuildAIProcessingStack(reason: "remote-provider-api-key")
    }

    func removeSelectedRemoteProviderAPIKey() {
        guard let selectedRemoteProviderID else { return }
        aiRemoteProviderSecretStore.removeAPIKey(providerID: selectedRemoteProviderID)
        setRemoteProviderAPIKeyDraft("")
        appendDiagnostic("API-Key für den gewählten Anbieter entfernt.")
        rebuildAIProcessingStack(reason: "remote-provider-api-key-removed")
    }

    func saveSelectedRemoteProvider() {
        guard let selectedRemoteProvider = selectedRemoteProvider else { return }

        saveSelectedRemoteProviderAPIKey()

        if selectedRemoteProvider.requiresAPIKey,
            !aiRemoteProviderSecretStore.hasAPIKey(providerID: selectedRemoteProvider.id)
        {
            appendDiagnostic(
                "Anbieter gespeichert. Hinterlege einen API-Key, um den Modellkatalog zu laden.")
            return
        }

        refreshSelectedRemoteProviderModels()
    }

    func refreshSelectedRemoteProviderModels() {
        guard let selectedRemoteProvider = selectedRemoteProvider else { return }
        refreshRemoteProviderModels(selectedRemoteProvider)
    }

    func refreshAllRemoteProviderModels() {
        for provider in remoteProviders where provider.isEnabled {
            refreshRemoteProviderModels(provider)
        }
    }

    private func refreshRemoteProviderModels(_ provider: AIRemoteProviderConfiguration) {
        guard modelRefreshTasks[provider.id] == nil else { return }
        let providerID = provider.id
        let providerName = provider.displayName
        let apiKey =
            aiRemoteProviderSecretStore.loadAPIKey(providerID: providerID) ?? ""
        if provider.requiresAPIKey,
            apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            appendDiagnostic("Für \(providerName) fehlt ein API-Key.")
            return
        }

        appendDiagnostic("Lade Modellkatalog für \(providerName)...")
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.modelRefreshTasks[providerID] = nil }
            do {
                let models = try await OpenAICompatibleRemoteTextProcessor.discoverModels(
                    configuration: provider,
                    apiKey: apiKey
                )
                self.updateRemoteProvider(id: providerID) { provider in
                    provider.discoveredModels = models
                }
                self.appendDiagnostic(
                    "Modellkatalog für \(providerName) aktualisiert: \(models.count) Modelle.")
            } catch {
                self.appendDiagnostic(
                    "Modellkatalog für \(providerName) konnte nicht geladen werden: \(error.localizedDescription)"
                )
            }
        }
        modelRefreshTasks[providerID] = task
    }

    func rebuildAIProcessingStack(reason: String) {
        aiProcessingService = AIProcessingService(providers: makeAIProviders())
        dictationRuntime.setAIProcessingService(aiProcessingService)
        let catalog = aiProcessingService.catalog()
        aiModels = catalog.allModels
        let fallbackModelID =
            catalog.availableModels.first?.id
            ?? catalog.allModels.first?.id

        if catalog.model(id: currentSelectedAIModelID()) == nil,
            currentSelectedAIModelID() != fallbackModelID
        {
            let previousSelection = currentSelectedAIModelID()
            synchronizeSelectedAIModel(fallbackModelID)
            if previousSelection != nil, fallbackModelID != nil {
                appendDiagnostic(
                    "Das zuvor gewählte AI-Modell ist nicht mehr verfügbar. Ein anderes verfügbares Modell wurde ausgewählt."
                )
            }
        }

        if currentAIProcessingEnabled(),
            let selectedAIModelID = currentSelectedAIModelID(),
            let selectedAIModel = catalog.model(id: selectedAIModelID),
            !selectedAIModel.availability.isAvailable
        {
            setAIProcessingEnabled(false)
            appendDiagnostic(
                "AI-Verarbeitung wurde deaktiviert, weil das ausgewählte Modell aktuell nicht verfügbar ist."
            )
        }

        appendAudit(
            "ai.catalog.refresh reason=\(reason) models=\(catalog.allModels.count) available=\(catalog.availableModels.count)"
        )
    }

    private func synchronizeSelectedAIModel(_ modelID: String?) {
        isSynchronizingModelSelection = true
        defer { isSynchronizingModelSelection = false }
        setSelectedAIModelID(modelID)
    }

    private var selectedRemoteProvider: AIRemoteProviderConfiguration? {
        guard let selectedRemoteProviderID else { return nil }
        return remoteProviders.first(where: { $0.id == selectedRemoteProviderID })
    }

    private func updateRemoteProvider(
        id providerID: String,
        _ update: (inout AIRemoteProviderConfiguration) -> Void
    ) {
        guard let index = remoteProviders.firstIndex(where: { $0.id == providerID }) else {
            return
        }

        var providers = remoteProviders
        var provider = providers[index]
        update(&provider)
        providers[index] = provider
        updateRemoteProviders(providers, reason: "remote-providers-updated")
    }

    private func updateRemoteProviders(
        _ providers: [AIRemoteProviderConfiguration],
        reason: String
    ) {
        remoteProviders = providers
        persistRemoteProviders(providers)
        rebuildAIProcessingStack(reason: reason)
    }

    private func makeAIProviders() -> [any AITextProcessingProviding] {
        var providers: [any AITextProcessingProviding] = [AppleFoundationTextProcessor()]

        for provider in remoteProviders where provider.isEnabled {
            if provider.requiresAPIKey,
                !aiRemoteProviderSecretStore.hasAPIKey(providerID: provider.id)
            {
                continue
            }
            providers.append(
                OpenAICompatibleRemoteTextProcessor(
                    configuration: provider,
                    credentialProvider: aiRemoteProviderSecretStore))
        }

        return providers
    }
}
