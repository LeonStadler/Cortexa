import AIProcessingCore
import ASRCore
import AudioCore
import SwiftUI

extension MacAppState {
    var menuBarIconName: String {
        switch recordingStatus {
        case .recording:
            return "mic.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        case .idle, .preparingSpeechModel:
            return "waveform"
        }
    }

    var menuBarTitle: String {
        ""
    }

    var hotkeyDisplayText: String {
        selectedHotkey.displayName
    }

    var holdShortcutDisplayText: String {
        holdShortcut.displayName
    }

    var latestDictationText: String {
        transcriptHistory.first?.text ?? lastTranscript
    }

    var dictationCapability: DictationCapability {
        if !onboardingStore.isComplete {
            return .unavailable
        }
        if !isStandardModelInstalled {
            return .unavailable
        }
        if microphonePermissionStatus != .granted {
            return .unavailable
        }

        if accessibilityPermissionStatus == .granted {
            return .fullSystemInsertion
        }

        return .limitedTranscription
    }

    var isOnboardingComplete: Bool {
        onboardingStore.isComplete
    }

    var isStandardModelInstalled: Bool {
        installedVoiceModelFileNames.contains(LocalVoiceModelCatalog.defaultModelFileName)
    }

    var isStandardModelDownloadBusy: Bool {
        guard
            let standardModel = voiceModels.first(where: {
                $0.id == LocalVoiceModelCatalog.defaultModelID
            })
        else { return false }
        return speechModelController.isVoiceModelBusy(standardModel)
    }

    var dictationBlockedReason: String? {
        if !onboardingStore.isComplete {
            return "Einrichtung erforderlich — bitte den Onboarding-Assistenten abschließen."
        }
        if !isStandardModelInstalled {
            return "Standard-Sprachmodell fehlt — bitte im Onboarding oder in den Einstellungen installieren."
        }
        return nil
    }

    var hotkeyHintText: String {
        switch recordingStatus {
        case .recording:
            return "Diktat stoppen: \(selectedHotkey.displayName)"
        case .idle, .error, .preparingSpeechModel:
            return "Diktat starten: \(selectedHotkey.displayName)"
        }
    }

    var hotkeyAdvisory: HotkeyAdvisory? {
        HotkeyAdvisor.advisory(for: selectedHotkey)
    }

    var holdShortcutAdvisory: HotkeyAdvisory? {
        if holdShortcut == selectedHotkey {
            return HotkeyAdvisory(
                severity: .critical,
                title: "Konflikt mit Start/Stop-Shortcut",
                message:
                    "Hold-to-dictate und der normale Diktier-Shortcut dürfen nicht dieselbe Kombination verwenden."
            )
        }
        return HotkeyAdvisor.advisory(for: holdShortcut)
    }

    var cancelShortcutAdvisory: HotkeyAdvisory? {
        if cancelShortcut == selectedHotkey || cancelShortcut == holdShortcut {
            return HotkeyAdvisory(
                severity: .warning,
                title: "Konflikt mit Diktier-Shortcuts",
                message:
                    "Der Abbrechen-Shortcut sollte nicht mit Start/Stopp oder Hold-to-dictate kollidieren."
            )
        }
        return HotkeyAdvisor.advisory(for: cancelShortcut)
    }

    var modeSwitchShortcutAdvisory: HotkeyAdvisory? {
        if modeSwitchShortcut == selectedHotkey || modeSwitchShortcut == holdShortcut
            || modeSwitchShortcut == cancelShortcut
        {
            return HotkeyAdvisory(
                severity: .warning,
                title: "Konflikt mit anderen Shortcuts",
                message:
                    "Der Moduswechsel-Shortcut sollte eine eigene, eindeutige Kombination verwenden."
            )
        }
        return HotkeyAdvisor.advisory(for: modeSwitchShortcut)
    }

    var statusBadgeText: String {
        switch recordingStatus {
        case .recording:
            return "Aufnahme läuft"
        case .error:
            return "Fehler"
        case .idle, .preparingSpeechModel:
            return "Bereit"
        }
    }

    var statusBadgeColor: Color {
        switch recordingStatus {
        case .recording:
            return .green
        case .error:
            return .red
        case .idle, .preparingSpeechModel:
            return .secondary
        }
    }

    var statusHintText: String {
        let latestDiagnosticLine = Self.latestDiagnosticLine(from: diagnosticsText)
        switch recordingStatus {
        case .recording:
            return lastTranscript.isEmpty
                ? "Mikrofon aktiv – sprich, um Text einzufügen."
                : "Letztes Transkript: \(Self.summarize(lastTranscript))"
        case .error:
            return Self.stripDiagnosticPrefix(latestDiagnosticLine)
        case .idle, .preparingSpeechModel:
            return lastTranscript.isEmpty
                ? "Bereit für ein neues Diktat."
                : "Letztes Transkript: \(Self.summarize(lastTranscript))"
        }
    }

    var permissionSummary: String {
        switch dictationCapability {
        case .fullSystemInsertion:
            return "Alle Berechtigungen erteilt."
        case .limitedTranscription:
            return
                "Bedienungshilfen fehlen. Diktate bleiben als Verlauf oder Zwischenablage verfügbar."
        case .unavailable:
            let missing = missingPermissionTargets
            return "Fehlende Berechtigungen: \(missing.joined(separator: ", "))."
        }
    }

    /// Kurztext für die Menüleisten-Popup-Zeile (verhindert breite Layouts durch lange Sätze).
    var menuBarCompactPermissionHint: String {
        let mic = microphonePermissionStatus != .granted
        let ax = accessibilityPermissionStatus != .granted
        switch (mic, ax) {
        case (true, true):
            return "Mikrofon & Bedienungshilfen prüfen"
        case (true, false):
            return "Mikrofon prüfen"
        case (false, true):
            return "Bedienungshilfen prüfen"
        case (false, false):
            return ""
        }
    }

    var missingPermissionTargets: [String] {
        var result: [String] = []
        if microphonePermissionStatus != .granted {
            result.append("Mikrofon")
        }
        if accessibilityPermissionStatus != .granted {
            result.append("Bedienungshilfen")
        }
        return result
    }

    var hasPermissionProblems: Bool {
        !missingPermissionTargets.isEmpty
    }

    var appSupportDirectoryURL: URL {
        Self.appSupportDirectory()
    }

    var appSupportDirectoryPathText: String {
        Self.appSupportDirectory().path
    }

    var dockVisibilityStatusText: String {
        showInDock
            ? "Im Dock sichtbar"
            : "Nur in der Menüleiste sichtbar"
    }

    var launchOnLoginStatusText: String {
        launchOnLoginEnabled
            ? "Beim Anmelden automatisch starten"
            : "Nicht beim Anmelden starten"
    }

    var availableQuickSettingsAIModels: [AIModelDescriptor] {
        aiModels.filter { $0.quickSettingsEligible && $0.availability.isAvailable }
    }

    var visibleAIModels: [AIModelDescriptor] {
        aiModels
    }

    var selectedAIModel: AIModelDescriptor? {
        guard let selectedAIModelID else { return nil }
        return aiModels.first(where: { $0.id == selectedAIModelID })
    }

    var selectedRemoteProvider: AIRemoteProviderConfiguration? {
        guard let selectedRemoteProviderID else { return nil }
        return remoteProviders.first(where: { $0.id == selectedRemoteProviderID })
    }

    var selectedVoiceProvider: VoiceProviderDescriptor? {
        voiceProviders.first(where: { $0.id == selectedVoiceProviderID })
    }

    var visibleVoiceModels: [VoiceModelDescriptor] {
        voiceModels.filter { $0.providerID == selectedVoiceProviderID }
    }

    var allVoiceModels: [VoiceModelDescriptor] {
        voiceModels
    }

    var visibleSelectableVoiceModels: [VoiceModelDescriptor] {
        voiceModels
    }

    var selectedVoiceModel: VoiceModelDescriptor? {
        voiceModels.first(where: { $0.id == selectedVoiceModelID })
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
        guard let selectedVoiceModel = activeVoiceModel else {
            return "Kein Speech-Modell ausgewählt."
        }
        return
            "\(selectedVoiceModel.displayName) unterstützt keine lokale Übersetzung nach Englisch."
    }

    var selectedVoiceModelLanguageOptions: [DictationLanguage] {
        guard let model = activeVoiceModel ?? selectedVoiceModel else {
            return [.auto] + DictationLanguage.allCases.filter { $0 != .auto }
        }
        let supported = VoiceModelCapabilityPolicy().supportedLanguages(for: model)
        return supported.filter { $0 == .auto } + supported.filter { $0 != .auto }
    }

    var menuBarLanguageOptions: [DictationLanguage] {
        selectedVoiceModelLanguageOptions.filter {
            $0 == .auto || visibleMenuBarLanguages.contains($0.rawValue) || $0 == selectedLanguage
        }
    }

    var selectedVoiceModelLanguageHintText: String? {
        guard let selectedVoiceModel else { return nil }
        if let languageCode = selectedVoiceModel.languageCode {
            let languageName =
                DictationLanguage(rawValue: languageCode)?.displayName ?? languageCode.uppercased()
            return
                "Dieses Modell ist auf \(languageName) festgelegt. Andere Sprachen erfordern einen Modellwechsel."
        }
        return nil
    }

    var selectedLanguageVoiceOverride: VoiceLanguageOverride? {
        guard selectedLanguage != .auto else { return nil }
        return voiceLanguageOverrides.first(where: { $0.languageCode == selectedLanguage.rawValue })
    }

    var effectiveAIProcessingEnabled: Bool {
        aiProcessingEnabled && (selectedAIModel?.availability.isAvailable ?? false)
    }

    var availableAIWritingStyles: [AIWritingStyle] {
        aiFormattingMode.allowedWritingStyles
    }

    var aiFormattingModeSupportsSalutation: Bool {
        aiFormattingMode.supportsSalutation
    }

    /// „Modus“ (Format/Zieltext) nur bei aktiver Aufgabe „Format / Modus“, nicht bei reiner Stil-/Anrede-Aufgabe.
    var aiShowsModeControls: Bool {
        aiTaskFormatEnabled
    }

    var aiShowsWritingStyleControls: Bool {
        aiTaskToneEnabled
    }

    var aiShowsSalutationControls: Bool {
        aiTaskSalutationEnabled && aiFormattingModeSupportsSalutation
    }

    var aiDerivedRevisionGoal: AIRevisionGoal {
        if aiTaskFormatEnabled {
            return .adaptFormat
        }
        if aiTaskToneEnabled {
            return .adjustTone
        }
        if aiTaskSalutationEnabled {
            return .adjustSalutation
        }
        return .cleanup
    }

    var aiProcessingConfiguration: AIProcessingConfiguration {
        AIProcessingConfiguration(
            enabled: effectiveAIProcessingEnabled,
            selectedModelID: selectedAIModelID,
            applyDuringLiveInsertion: aiProcessingApplyDuringLiveInsertion,
            applyToFinalResult: aiProcessingApplyToFinalResult,
            revisionGoal: aiDerivedRevisionGoal,
            formattingMode: aiFormattingMode,
            style: aiTaskToneEnabled && availableAIWritingStyles.contains(aiWritingStyle)
                ? aiWritingStyle : .none,
            salutation: aiTaskSalutationEnabled && aiFormattingModeSupportsSalutation
                ? aiSalutation : .none,
            cleanupEnabled: aiTaskCleanupEnabled,
            cleanupIntensity: aiCleanupIntensity,
            toneAdjustmentEnabled: aiTaskToneEnabled,
            salutationAdjustmentEnabled: aiTaskSalutationEnabled,
            formatAdaptationEnabled: aiTaskFormatEnabled
        )
    }

    var audioProcessingConfiguration: AudioProcessingConfiguration {
        AudioProcessingConfiguration(
            inputLevelCompensationEnabled: automaticMicrophoneGainBoost,
            silenceRemovalEnabled: silenceRemovalEnabled,
            dynamicNormalizationEnabled: dynamicNormalizationEnabled,
            noiseSuppressionLevel: Float(noiseSuppressionLevel)
        )
    }

    var soundFeedbackConfiguration: SoundFeedbackConfiguration {
        SoundFeedbackConfiguration(
            enabled: soundEffectsEnabled,
            volume: soundEffectsVolume
        )
    }

    private static func summarize(_ text: String, limit: Int = 120) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else {
            return trimmed
        }
        return "\(trimmed.prefix(limit))…"
    }

    private static func stripDiagnosticPrefix(_ diagnostic: String) -> String {
        guard let closingBracket = diagnostic.firstIndex(of: "]") else {
            return diagnostic
        }
        let nextIndex = diagnostic.index(after: closingBracket)
        return diagnostic[nextIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func latestDiagnosticLine(from diagnostics: String) -> String {
        diagnostics
            .split(separator: "\n", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? diagnostics
    }
}
