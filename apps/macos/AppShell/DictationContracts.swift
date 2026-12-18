import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import JobPersistence
import SnippetCore

enum DictationMode: Sendable {
    case finalize
    case streaming
}

enum DictationRuntimeStatus: Equatable, Sendable {
    case idle
    case recording
    case error
    case preparingSpeechModel

    var displayValue: String {
        switch self {
        case .idle: "Idle"
        case .recording: "Recording"
        case .error: "Error"
        case .preparingSpeechModel: "Preparing speech model"
        }
    }

    var isTerminal: Bool {
        self == .idle || self == .error
    }
}

enum DictationLanguage: String, CaseIterable, Identifiable, Sendable {
    case german = "de"
    case english = "en"
    case french = "fr"
    case spanish = "es"
    case italian = "it"
    case dutch = "nl"
    case portuguese = "pt"
    case polish = "pl"
    case turkish = "tr"
    case czech = "cs"
    case chinese = "zh"
    case auto = "auto"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .german:
            return "Deutsch"
        case .english:
            return "Englisch"
        case .french:
            return "Französisch"
        case .spanish:
            return "Spanisch"
        case .italian:
            return "Italienisch"
        case .dutch:
            return "Niederländisch"
        case .portuguese:
            return "Portugiesisch"
        case .polish:
            return "Polnisch"
        case .turkish:
            return "Türkisch"
        case .czech:
            return "Tschechisch"
        case .chinese:
            return "Chinesisch"
        case .auto:
            return "Auto"
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .german):
            return "German"
        case ("en", .english):
            return "English"
        case ("en", .french):
            return "French"
        case ("en", .spanish):
            return "Spanish"
        case ("en", .italian):
            return "Italian"
        case ("en", .dutch):
            return "Dutch"
        case ("en", .portuguese):
            return "Portuguese"
        case ("en", .polish):
            return "Polish"
        case ("en", .turkish):
            return "Turkish"
        case ("en", .czech):
            return "Czech"
        case ("en", .chinese):
            return "Chinese"
        case ("en", .auto):
            return "Auto"
        default:
            return displayName
        }
    }

    var asrHint: String? {
        switch self {
        case .german:
            return "de"
        case .english:
            return "en"
        case .french:
            return "fr"
        case .spanish:
            return "es"
        case .italian:
            return "it"
        case .dutch:
            return "nl"
        case .portuguese:
            return "pt"
        case .polish:
            return "pl"
        case .turkish:
            return "tr"
        case .czech:
            return "cs"
        case .chinese:
            return "zh"
        case .auto:
            return "auto"
        }
    }

    var locale: Locale {
        switch self {
        case .german:
            return Locale(identifier: "de_DE")
        case .english:
            return Locale(identifier: "en_US")
        case .french:
            return Locale(identifier: "fr_FR")
        case .spanish:
            return Locale(identifier: "es_ES")
        case .italian:
            return Locale(identifier: "it_IT")
        case .dutch:
            return Locale(identifier: "nl_NL")
        case .portuguese:
            return Locale(identifier: "pt_PT")
        case .polish:
            return Locale(identifier: "pl_PL")
        case .turkish:
            return Locale(identifier: "tr_TR")
        case .czech:
            return Locale(identifier: "cs_CZ")
        case .chinese:
            return Locale(identifier: "zh_CN")
        case .auto:
            return Locale.current
        }
    }
}

enum TranslationOutputMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case english

    var id: String { rawValue }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .original):
            return "Original"
        case ("en", .english):
            return "English"
        case (_, .original):
            return "Keine Übersetzung"
        case (_, .english):
            return "Nach Englisch"
        }
    }

}

enum DictationPerformance: String, CaseIterable, Identifiable, Sendable {
    case auto
    case fast
    case balanced
    case accurate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:
            return "Auto"
        case .fast:
            return "Schnell"
        case .balanced:
            return "Ausgeglichen"
        case .accurate:
            return "Präzise"
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .auto):
            return "Auto"
        case ("en", .fast):
            return "Fast"
        case ("en", .balanced):
            return "Balanced"
        case ("en", .accurate):
            return "Accurate"
        default:
            return displayName
        }
    }
}

enum TextTargetPolicy: String, CaseIterable, Sendable {
    case startOrFirst
    case startOnly
    case shortcut
}

struct TextTargetPreferences: Equatable, Sendable {
    var live = TextTargetPolicy.startOrFirst
    var finalize = TextTargetPolicy.startOrFirst
    var resumeAfterFocusLoss = true

    func policy(for mode: DictationMode) -> TextTargetPolicy {
        mode == .streaming ? live : finalize
    }
}

struct DictationStartOptions: Sendable {
    // In-memory only. Neither AX handles nor field contents belong in a durable attempt.
    var startTarget: LockedTextTarget?
    var targetPreferences = TextTargetPreferences()
    let mode: DictationMode
    let language: DictationLanguage
    let translationOutput: TranslationOutputMode
    let performance: DictationPerformance
    let selectedVoiceProviderID: String
    let selectedVoiceModelID: String
    let liveRewriteScope: LiveRewriteScope
    let snippetRules: [SnippetRule]
    let finalResultDeliveryMode: FinalResultDeliveryMode
    let clipboardFallbackWhenNoTarget: Bool
    let simulateKeypresses: Bool
    let restoreClipboardAfterPaste: Bool
    let autoSendAfterPaste: Bool
    let muteMusicWhileDictating: Bool
    let asrInitialPrompt: String?
    let dictionaryTerms: [String]
    let liveContextText: String?
    let finalContextText: String?
    let aiProcessing: AIProcessingConfiguration
    let audioProcessing: AudioProcessingConfiguration
    let soundFeedback: SoundFeedbackConfiguration
}

enum FinalResultDeliveryMode: String, CaseIterable, Identifiable, Sendable {
    case insert
    case clipboardOnly

    var id: String { rawValue }
}

enum FinalTranscriptDeliveryOutcome: Equatable {
    case inserted
    case copiedToClipboard
    case historyOnlyNoTarget
    case failed(String)

    var persistedStatus: DictationDeliveryStatus {
        switch self {
        case .inserted:
            return .inserted
        case .copiedToClipboard:
            return .copiedToClipboard
        case .historyOnlyNoTarget:
            return .notRequested
        case .failed:
            return .failed
        }
    }

    var persistedFailureDetail: String? {
        guard case .failed(let reason) = self else { return nil }
        return reason
    }
}

struct FinalTranscriptEvent {
    let text: String
    let languageCode: String
    let mode: DictationMode
    let deliveryOutcome: FinalTranscriptDeliveryOutcome
    let jobID: UUID?

    init(
        text: String,
        languageCode: String,
        mode: DictationMode,
        deliveryOutcome: FinalTranscriptDeliveryOutcome,
        jobID: UUID? = nil
    ) {
        self.text = text
        self.languageCode = languageCode
        self.mode = mode
        self.deliveryOutcome = deliveryOutcome
        self.jobID = jobID
    }
}

struct RecoverableDictationSummary: Identifiable, Equatable {
    let id: UUID
    let createdAt: Date
    let state: DictationJobState
    let modelID: String
    let languageCode: String
    let confirmedSampleCount: Int64
    let hasConfirmedAudio: Bool
    let canReprocessAudio: Bool
    let canResumeTextProcessing: Bool
    let canReprocessText: Bool
    let audioReprocessingUnavailableReason: AudioReprocessingUnavailableReason?
    let failureMessage: String?
}

enum AudioReprocessingUnavailableReason: Equatable {
    case missingASRConfiguration
    case modelNotInCatalog(modelID: String)
    case modelArtifactMissing(modelID: String)
    case modelArtifactResolutionFailed(modelID: String, detail: String)
}

enum DictationRuntimeError: LocalizedError {
    case alreadyRunning
    case notRunning
    case microphonePermissionDenied
    case accessibilityPermissionDenied
    case focusedElementUnavailable
    case unsupportedTextTarget
    case sessionFinalizationInterrupted
    case invalidAudioPipeline
    case audioConversionFailed(String)
    case audioBufferUnavailable
    case unsafePasteFallback
    case audioRetentionCleanupFailed([String])
    case pendingDeletionCleanupFailed([String])

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "Diktat läuft bereits."
        case .notRunning:
            return "Kein aktives Diktat."
        case .microphonePermissionDenied:
            return "Mikrofonberechtigung fehlt."
        case .accessibilityPermissionDenied:
            return "Bedienungshilfen-Berechtigung fehlt."
        case .focusedElementUnavailable:
            return "Kein fokussiertes Textfeld gefunden."
        case .unsupportedTextTarget:
            return "Das fokussierte Element unterstützt keine Texteingabe."
        case .sessionFinalizationInterrupted:
            return "Die Diktatfinalisierung wurde beendet, weil sich der Sessionzustand geändert hat."
        case .invalidAudioPipeline:
            return "Audio-Pipeline konnte nicht initialisiert werden."
        case let .audioConversionFailed(reason):
            return "Audio-Konvertierung fehlgeschlagen: \(reason)"
        case .audioBufferUnavailable:
            return "Audio-Puffer konnte nicht erstellt oder gelesen werden."
        case .unsafePasteFallback:
            return
                "Paste-Fallback wurde blockiert, weil der Fokus nicht mehr auf der ursprünglichen Ziel-App liegt."
        case let .audioRetentionCleanupFailed(failures):
            return "Audio-Aufbewahrung konnte nicht vollständig bereinigt werden: \(failures.joined(separator: "; "))"
        case let .pendingDeletionCleanupFailed(failures):
            return "Ausstehende Diktatlöschungen konnten nicht vollständig abgeschlossen werden: \(failures.joined(separator: "; "))"
        }
    }
}
