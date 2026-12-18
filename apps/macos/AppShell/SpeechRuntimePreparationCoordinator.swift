import ASRCore
import Foundation

struct SpeechRuntimePreparationState: Sendable {
    let isPrepared: Bool
    let isPreparing: Bool
    let hasActiveSession: Bool
}

struct SpeechRuntimePreparationOperations {
    let cancelPendingUnloadAndWait: @Sendable () async -> Void
    let prepareInstalledRuntime: @Sendable () async throws -> InstalledWhisperRuntime
    let preparationState: @Sendable () -> SpeechRuntimePreparationState
    let modelExists: @Sendable (URL) -> Bool
    let makeBootstrapConfiguration: () -> ASRConfig
    let isSessionIdle: @Sendable () -> Bool
    let prepareBootstrapModel: @Sendable (URL, ASRConfig, @escaping @Sendable () -> Bool) async throws -> Void
    let scheduleUnload: @Sendable () -> Void
    let publishErrorStatus: @Sendable (UInt64) -> Void
    let publishDiagnostic: @Sendable (String) -> Void
    let publishDebug: @Sendable (String) -> Void
}

/// Owns the separate app-start/onboarding path that prepares the bundled runtime and may warm
/// its installed default model. Session preparation for an actual dictation remains separate.
struct SpeechRuntimePreparationCoordinator {
    private let operations: SpeechRuntimePreparationOperations

    init(operations: SpeechRuntimePreparationOperations) {
        self.operations = operations
    }

    func prepareRuntime(statusGeneration: UInt64) async {
        await operations.cancelPendingUnloadAndWait()
        do {
            _ = try await operations.prepareInstalledRuntime()
        } catch {
            reportFailure(error, statusGeneration: statusGeneration)
        }
    }

    func prepareRuntimeIfModelAvailable(statusGeneration: UInt64) async {
        await operations.cancelPendingUnloadAndWait()
        do {
            let runtime = try await operations.prepareInstalledRuntime()
            let state = operations.preparationState()
            guard !state.isPrepared, !state.isPreparing, !state.hasActiveSession else { return }

            let modelURL = runtime.modelsDirectoryURL.appendingPathComponent(runtime.defaultModelFileName)
            guard operations.modelExists(modelURL) else {
                operations.publishDiagnostic("Standard speech model is not installed yet.")
                operations.publishDebug("runtime.prepare.skip model_missing=\(runtime.defaultModelFileName)")
                return
            }

            let configuration = operations.makeBootstrapConfiguration()
            guard operations.isSessionIdle() else { return }
            let isSessionIdle = operations.isSessionIdle
            try await operations.prepareBootstrapModel(modelURL, configuration) {
                isSessionIdle()
            }
            operations.publishDiagnostic("ASR runtime ready (standard model loaded).")
            operations.publishDebug("runtime.prepare.ready model=\(modelURL.lastPathComponent)")
            operations.scheduleUnload()
        } catch is CancellationError {
            return
        } catch {
            reportFailure(error, statusGeneration: statusGeneration)
        }
    }

    private func reportFailure(_ error: Error, statusGeneration: UInt64) {
        operations.publishErrorStatus(statusGeneration)
        operations.publishDiagnostic("ASR init failed: \(error.localizedDescription)")
        operations.publishDebug("runtime.prepare.failed error=\(error.localizedDescription)")
    }
}
