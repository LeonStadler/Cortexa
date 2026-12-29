import AVFoundation
import Combine
import Foundation

@MainActor
final class PermissionCoordinator: ObservableObject {
    private let permissionController: PermissionControlling
    private let dictationRuntime: DictationRuntimeControlling
    @Published private(set) var microphonePermissionStatus: PermissionStatus = .notDetermined
    @Published private(set) var accessibilityPermissionStatus: PermissionStatus = .notDetermined
    private let registerSelectedHotkey: (Bool) -> Void
    private let appendDiagnostic: (String) -> Void
    private let appendDebug: (String) -> Void
    private let isDebugModeEnabled: () -> Bool
    private var permissionPollTask: Task<Void, Never>?

    init(
        permissionController: PermissionControlling,
        dictationRuntime: DictationRuntimeControlling,
        registerSelectedHotkey: @escaping (Bool) -> Void,
        appendDiagnostic: @escaping (String) -> Void,
        appendDebug: @escaping (String) -> Void,
        isDebugModeEnabled: @escaping () -> Bool
    ) {
        self.permissionController = permissionController
        self.dictationRuntime = dictationRuntime
        self.registerSelectedHotkey = registerSelectedHotkey
        self.appendDiagnostic = appendDiagnostic
        self.appendDebug = appendDebug
        self.isDebugModeEnabled = isDebugModeEnabled
    }

    func stop() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    func refreshPermissionStates() {
        let microphoneStatus = permissionController.microphoneStatus()
        if microphonePermissionStatus != microphoneStatus {
            microphonePermissionStatus = microphoneStatus
        }

        let accessibilityStatus = permissionController.accessibilityStatus()
        if accessibilityPermissionStatus != accessibilityStatus {
            accessibilityPermissionStatus = accessibilityStatus
        }

        if isDebugModeEnabled() {
            let rawMic = AVCaptureDevice.authorizationStatus(for: .audio)
            appendDebug(
                "permissions.microphone raw=\(String(describing: rawMic)) mapped=\(microphoneStatus)"
            )
            appendDebug(
                "permissions.accessibility mapped=\(accessibilityStatus) trusted=\(accessibilityStatus == .granted)"
            )
        }
    }

    func refreshPermissionStatesAfterUserFacingPermissionStep() {
        refreshPermissionsAfterExternalEvent(reason: "user-facing")
    }

    func requestMicrophoneAccessFromSettings() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            switch status {
            case .authorized:
                self.refreshPermissionStatesAfterUserFacingPermissionStep()
            case .notDetermined:
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                self.refreshPermissionStatesAfterUserFacingPermissionStep()
                if !granted {
                    self.appendDiagnostic("Mikrofonzugriff wurde nicht erteilt.")
                }
            case .denied, .restricted:
                self.openMicrophoneSettings()
            @unknown default:
                self.refreshPermissionStatesAfterUserFacingPermissionStep()
            }
        }
    }

    func requestAccessibilityAccessFromSettings() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.permissionController.accessibilityStatus() == .granted {
                self.refreshPermissionStatesAfterUserFacingPermissionStep()
                return
            }
            // The native AX prompt contains the single, correct entry point to
            // System Settings. Opening the pane here as well creates two competing
            // windows and makes users toggle an already-present entry off and on.
            self.dictationRuntime.promptAccessibilityTrustFromUser()
            self.refreshPermissionStatesAfterUserFacingPermissionStep()
            self.schedulePermissionRefresh()
        }
    }

    func openMicrophoneSettings() {
        dictationRuntime.openMicrophoneSettings()
        schedulePermissionRefresh()
    }

    func openAccessibilitySettings() {
        dictationRuntime.openAccessibilitySettings()
        schedulePermissionRefresh()
    }

    // Only poll after an explicit trip to System Settings or an AX prompt,
    // where macOS provides no completion callback.
    private func schedulePermissionRefresh() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { @MainActor [weak self] in
            for delay in [400, 1_200, 2_500, 5_000] {
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                self.refreshPermissionsAfterExternalEvent(reason: "permission-poll")
                if self.microphonePermissionStatus == .granted,
                   self.accessibilityPermissionStatus == .granted { return }
            }
        }
    }

    @discardableResult
    func refreshPermissionsAfterExternalEvent(reason: String) -> Bool {
        let beforeMic = microphonePermissionStatus
        let beforeAX = accessibilityPermissionStatus
        refreshPermissionStates()
        guard beforeMic != microphonePermissionStatus || beforeAX != accessibilityPermissionStatus
        else { return false }
        registerSelectedHotkey(true)
        appendDiagnostic("Berechtigungen geändert (\(reason))")
        return true
    }
}
