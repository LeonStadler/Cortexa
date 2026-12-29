import AppKit
import Foundation

@MainActor
final class SessionEntryController {
    private let dictationRuntime: DictationRuntimeControlling
    private let currentStartOptions: () -> DictationStartOptions
    private let refreshPermissionStates: () -> Void
    private let appendAudit: (String) -> Void
    private let appendDiagnostic: (String) -> Void
    private let currentRecordingStatus: () -> String
    private let currentSelectedLanguageRawValue: () -> String
    private let currentPerformanceProfileRawValue: () -> String
    private let canStartDictation: () -> Bool
    private let dictationBlockedReason: () -> String?
    private let isSessionActive: () -> Bool
    private let holdToDictateEnabled: () -> Bool
    private var holdSessionActive = false
    private var runtimeCommandTask: Task<Void, Never>?

    init(
        dictationRuntime: DictationRuntimeControlling,
        currentStartOptions: @escaping () -> DictationStartOptions,
        refreshPermissionStates: @escaping () -> Void,
        appendAudit: @escaping (String) -> Void,
        appendDiagnostic: @escaping (String) -> Void,
        currentRecordingStatus: @escaping () -> String,
        currentSelectedLanguageRawValue: @escaping () -> String,
        currentPerformanceProfileRawValue: @escaping () -> String,
        canStartDictation: @escaping () -> Bool = { true },
        dictationBlockedReason: @escaping () -> String? = { nil },
        isSessionActive: @escaping () -> Bool,
        holdToDictateEnabled: @escaping () -> Bool
    ) {
        self.dictationRuntime = dictationRuntime
        self.currentStartOptions = currentStartOptions
        self.refreshPermissionStates = refreshPermissionStates
        self.appendAudit = appendAudit
        self.appendDiagnostic = appendDiagnostic
        self.currentRecordingStatus = currentRecordingStatus
        self.currentSelectedLanguageRawValue = currentSelectedLanguageRawValue
        self.currentPerformanceProfileRawValue = currentPerformanceProfileRawValue
        self.canStartDictation = canStartDictation
        self.dictationBlockedReason = dictationBlockedReason
        self.isSessionActive = isSessionActive
        self.holdToDictateEnabled = holdToDictateEnabled
    }

    func resetHoldSessionActive() {
        holdSessionActive = false
    }

    func cancelRuntime() {
        scheduleRuntimeCommand { [dictationRuntime] in
            await dictationRuntime.cancel()
        }
    }

    func handleHoldShortcutPressed() {
        appendAudit("hotkey.hold.press recordingStatus=\(currentRecordingStatus())")
        guard holdToDictateEnabled() else { return }
        guard !holdSessionActive else { return }
        guard !isSessionActive() else { return }
        guard ensureDictationCanStart() else { return }

        holdSessionActive = true
        startTranscriptionForShortcut()
    }

    func handleHoldShortcutReleased() {
        appendAudit("hotkey.hold.release recordingStatus=\(currentRecordingStatus())")
        guard holdSessionActive else { return }
        holdSessionActive = false
        guard isSessionActive() else { return }
        requestRuntimeToggle(options: currentStartOptions())
    }

    func toggleTranscriptionFromUI() {
        if isSessionActive() {
            appendAudit("session.toggle stop")
            holdSessionActive = false
            requestRuntimeToggle(options: currentStartOptions())
            return
        }

        guard ensureDictationCanStart() else { return }
        startTranscriptionForShortcut()
    }

    func toggleTranscriptionFromMenuBar() {
        if isSessionActive() {
            toggleTranscriptionFromUI()
            return
        }

        refreshPermissionStates()

        let options = currentStartOptions()
        appendAudit(
            "session.toggle.menuBar start mode=\(options.mode) language=\(currentSelectedLanguageRawValue()) profile=\(currentPerformanceProfileRawValue())"
        )

        guard ensureDictationCanStart() else { return }

        requestRuntimeStart(options: options)
    }

    func startTranscriptionForShortcut() {
        refreshPermissionStates()

        guard ensureDictationCanStart() else { return }

        let options = currentStartOptions()
        appendAudit(
            "session.toggle start mode=\(options.mode) language=\(currentSelectedLanguageRawValue()) profile=\(currentPerformanceProfileRawValue())"
        )

        requestRuntimeToggle(options: options)
    }

    private func ensureDictationCanStart() -> Bool {
        guard !AppUninstaller.isBusy else { return false }
        guard canStartDictation() else {
            if let reason = dictationBlockedReason() {
                appendDiagnostic(reason)
            } else {
                appendDiagnostic("Diktat ist derzeit nicht verfügbar.")
            }
            return false
        }
        return true
    }

    private func requestRuntimeToggle(options: DictationStartOptions) {
        scheduleRuntimeCommand { [dictationRuntime] in
            await dictationRuntime.toggle(options: options)
        }
    }

    private func requestRuntimeStart(options: DictationStartOptions) {
        scheduleRuntimeCommand { [dictationRuntime] in
            await dictationRuntime.start(options: options)
        }
    }

    private func scheduleRuntimeCommand(_ operation: @escaping () async -> Void) {
        let previousCommand = runtimeCommandTask
        runtimeCommandTask = Task { @MainActor in
            await previousCommand?.value
            await operation()
        }
    }
}
