import ASRCore
import Foundation

actor BundledWhisperCLIRuntimeCoordinator {
    typealias PrepareOperation = @Sendable () async throws -> InstalledWhisperRuntime

    private let prepareOperation: PrepareOperation
    private var installedRuntime: InstalledWhisperRuntime?
    private var preparationTask: Task<InstalledWhisperRuntime, Error>?
    private var preparationGeneration: UUID?

    init() {
        self.prepareOperation = {
            try Self.prepareBundledRuntime()
        }
    }

    init(prepareOperation: @escaping PrepareOperation) {
        self.prepareOperation = prepareOperation
    }

    func prepare() async throws -> InstalledWhisperRuntime {
        if let installedRuntime { return installedRuntime }

        let preparation = preparationTaskForNextRequest()
        do {
            let runtime = try await preparation.task.value
            if let installedRuntime { return installedRuntime }
            guard preparationGeneration == preparation.generation else {
                throw CancellationError()
            }
            installedRuntime = runtime
            preparationTask = nil
            preparationGeneration = nil
            return runtime
        } catch {
            if preparationGeneration == preparation.generation {
                preparationTask = nil
                preparationGeneration = nil
            }
            throw error
        }
    }

    private func preparationTaskForNextRequest() -> (
        task: Task<InstalledWhisperRuntime, Error>, generation: UUID
    ) {
        if let preparationTask, let preparationGeneration {
            return (preparationTask, preparationGeneration)
        }

        let generation = UUID()
        let task = Task.detached(priority: .utility) { [prepareOperation] in
            try await prepareOperation()
        }
        preparationTask = task
        preparationGeneration = generation
        return (task, generation)
    }

    private static func prepareBundledRuntime() throws -> InstalledWhisperRuntime {
        let runtime = try BundledWhisperRuntimeInstaller.syncRuntimeCLIOnly(
            bundle: .main,
            appName: "WisprLocal")
        try BundledWhisperRuntimeInstaller.validateRuntimeCLI(
            at: runtime.cliURL,
            timeout: 5)
        return runtime
    }
}
