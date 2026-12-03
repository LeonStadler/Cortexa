import ASRCore
import Foundation

enum AppStartupMode: Equatable {
    case standard
    case isolatedTest
}

struct AppStartupConfiguration {
    let audioRetentionPolicy: AudioRetentionPolicy
    let selectedModelRuntime: VoiceModelRuntime?
    let onboardingIsComplete: Bool
    let voiceModelActiveDuration: VoiceModelActiveDuration
    let mode: AppStartupMode
}

@MainActor
struct AppStartupDataOperations {
    let loadSnippets: () -> Void
    let loadDictionary: () -> Void
    let performMaintenance: (AudioRetentionPolicy) async -> AppStartupMaintenanceReport
    let appendDiagnostic: (String) -> Void
    let loadHistory: () async -> Void
    let refreshRecoverableDictations: () async -> Void
    let updateCapabilitySummary: () -> Void
    let rebuildAIProcessingStack: (String) -> Void
    let updateUpdaterState: () -> Void
}

@MainActor
struct AppStartupRuntimeOperations {
    let setVoiceModelActiveDuration: (VoiceModelActiveDuration) -> Void
    let prepareRuntime: () -> Void
    let prepareRuntimeIfModelAvailable: () -> Void
}

@MainActor
struct AppStartupLifecycleOperations {
    let installControllerObservations: () -> Void
    let refreshPermissionStates: () -> Void
    let beginPermissionLaunchStabilization: () -> Void
    let schedulePermissionRefresh: () -> Void
    let applyActivationPolicy: () -> Void
    let syncLaunchOnLogin: () -> Void
    let startAppLifecycle: () -> Void
}

@MainActor
struct AppStartupOperations {
    let data: AppStartupDataOperations
    let runtime: AppStartupRuntimeOperations
    let lifecycle: AppStartupLifecycleOperations
}

@MainActor
final class AppStartupCoordinator {
    private let operations: AppStartupOperations

    init(operations: AppStartupOperations) {
        self.operations = operations
    }

    func start(configuration: AppStartupConfiguration) async {
        operations.data.loadSnippets()
        operations.data.loadDictionary()

        let maintenanceReport = await operations.data.performMaintenance(configuration.audioRetentionPolicy)
        for event in maintenanceReport.events {
            operations.data.appendDiagnostic(AppStartupMaintenanceDiagnosticMapper.message(for: event))
        }

        operations.data.updateCapabilitySummary()
        operations.data.rebuildAIProcessingStack("initial-load")
        operations.data.updateUpdaterState()
        operations.runtime.setVoiceModelActiveDuration(configuration.voiceModelActiveDuration)

        if SpeechRuntimeBootstrapPolicy.shouldPrepareWhisperRuntime(for: configuration.selectedModelRuntime) {
            operations.runtime.prepareRuntime()
            if configuration.onboardingIsComplete {
                operations.runtime.prepareRuntimeIfModelAvailable()
            }
        }

        operations.lifecycle.installControllerObservations()
        operations.lifecycle.refreshPermissionStates()
        operations.lifecycle.beginPermissionLaunchStabilization()

        if configuration.mode == .standard {
            operations.lifecycle.schedulePermissionRefresh()
            operations.lifecycle.applyActivationPolicy()
            operations.lifecycle.syncLaunchOnLogin()
            operations.lifecycle.startAppLifecycle()
        }

        await operations.data.loadHistory()
        await operations.data.refreshRecoverableDictations()
    }
}
