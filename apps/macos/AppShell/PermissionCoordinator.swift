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
    var onMicrophonePermissionStepCompleted: (() -> Void)?
    private var permissionPollTask: Task<Void, Never>?
    private var stabilizationTask: Task<Void, Never>?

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
        stabilizationTask?.cancel()
        stabilizationTask = nil
    }

    func beginLaunchPermissionStabilization() {
        refreshPermissionStates()
        scheduleStabilizedRefreshes(
            reason: "launch",
            delaysNanoseconds: [200_000_000, 800_000_000, 2_000_000_000, 4_000_000_000]
        )
    }

    func refreshPermissionStates() {
        let rawMic = AVCaptureDevice.authorizationStatus(for: .audio)
        let microphoneStatus = permissionController.microphoneStatus()
        self.microphonePermissionStatus = microphoneStatus

        let accessibilityStatus = permissionController.accessibilityStatus()
        self.accessibilityPermissionStatus = accessibilityStatus

        if isDebugModeEnabled() {
            appendDebug(
                "permissions.microphone raw=\(String(describing: rawMic)) mapped=\(microphoneStatus)"
            )
            appendDebug(
                "permissions.accessibility mapped=\(accessibilityStatus) trusted=\(accessibilityStatus == .granted)"
            )
        }
    }

    func refreshPermissionStatesAfterUserFacingPermissionStep() {
        refreshPermissionStates()
        scheduleStabilizedRefreshes(
            reason: "user-facing",
            delaysNanoseconds: [350_000_000, 900_000_000, 1_800_000_000]
        )
    }

    func requestMicrophoneAccessFromSettings() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            switch status {
            case .authorized:
                self.refreshPermissionStatesAfterUserFacingPermissionStep()
                self.onMicrophonePermissionStepCompleted?()
            case .notDetermined:
                let granted = await withCheckedContinuation {
                    (continuation: CheckedContinuation<Bool, Never>) in
                    AVCaptureDevice.requestAccess(for: .audio) { ok in
                        DispatchQueue.main.async {
                            continuation.resume(returning: ok)
                        }
                    }
                }
                self.refreshPermissionStatesAfterUserFacingPermissionStep()
                if !granted {
                    self.appendDiagnostic("Mikrofonzugriff wurde nicht erteilt.")
                } else {
                    self.onMicrophonePermissionStepCompleted?()
                }
            case .denied, .restricted:
                self.openMicrophoneSettings()
                self.schedulePermissionRefresh()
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

    func schedulePermissionRefresh(extended: Bool = false) {
        permissionPollTask?.cancel()
        permissionPollTask = Task { @MainActor [weak self] in
            let delaysNanoseconds: [UInt64] =
                extended
                ? [400_000_000, 1_200_000_000, 2_500_000_000, 5_000_000_000, 8_000_000_000]
                : [400_000_000, 1_200_000_000, 2_500_000_000, 5_000_000_000]
            for delay in delaysNanoseconds {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                self?.refreshPermissionsAfterExternalEvent(reason: "permission-poll")
            }
        }
    }

    func refreshPermissionsAfterExternalEvent(reason: String) {
        let beforeMic = microphonePermissionStatus
        let rawAXBefore = permissionController.accessibilityStatus()
        refreshPermissionStates()
        let afterMic = microphonePermissionStatus
        let rawAXAfter = permissionController.accessibilityStatus()
        if beforeMic != afterMic || rawAXBefore != rawAXAfter {
            registerSelectedHotkey(true)
            appendDiagnostic("Berechtigungen geändert (\(reason))")
        }
    }

    private func scheduleStabilizedRefreshes(reason: String, delaysNanoseconds: [UInt64]) {
        stabilizationTask?.cancel()
        stabilizationTask = Task { @MainActor [weak self] in
            for delay in delaysNanoseconds {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                self.refreshPermissionsAfterExternalEvent(reason: "stabilize-\(reason)")
            }
        }
    }

}
