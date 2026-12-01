import ASRCore
import Foundation

@MainActor
final class AppOperationalRefreshCoordinator {
    private let registerSelectedHotkey: (Bool) -> Void
    private let updateCapabilitySummary: () -> Void
    private let rebuildAIProcessingStack: (String) -> Void
    private let refreshPermissionsAfterExternalEvent: (String) -> Void
    private let prepareRuntime: () -> Void
    private let prepareRuntimeIfModelAvailable: () -> Void
    private let updateUpdaterState: () -> Void
    private let appendAudit: (String) -> Void

    init(
        registerSelectedHotkey: @escaping (Bool) -> Void,
        updateCapabilitySummary: @escaping () -> Void,
        rebuildAIProcessingStack: @escaping (String) -> Void,
        refreshPermissionsAfterExternalEvent: @escaping (String) -> Void,
        prepareRuntime: @escaping () -> Void,
        prepareRuntimeIfModelAvailable: @escaping () -> Void,
        updateUpdaterState: @escaping () -> Void,
        appendAudit: @escaping (String) -> Void
    ) {
        self.registerSelectedHotkey = registerSelectedHotkey
        self.updateCapabilitySummary = updateCapabilitySummary
        self.rebuildAIProcessingStack = rebuildAIProcessingStack
        self.refreshPermissionsAfterExternalEvent = refreshPermissionsAfterExternalEvent
        self.prepareRuntime = prepareRuntime
        self.prepareRuntimeIfModelAvailable = prepareRuntimeIfModelAvailable
        self.updateUpdaterState = updateUpdaterState
        self.appendAudit = appendAudit
    }

    func refresh(
        reason: String,
        selectedModelRuntime: VoiceModelRuntime?,
        onboardingIsComplete: Bool
    ) {
        registerSelectedHotkey(true)
        updateCapabilitySummary()
        rebuildAIProcessingStack(reason)
        refreshPermissionsAfterExternalEvent(reason)
        if SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: selectedModelRuntime) {
            if onboardingIsComplete {
                prepareRuntimeIfModelAvailable()
            } else {
                prepareRuntime()
            }
        }
        updateUpdaterState()
        appendAudit("lifecycle.refresh reason=\(reason)")
    }
}
