import ASRCore
import Foundation

enum SpeechRecognitionRuntimeEvent {
    case partial(sessionID: UUID, PartialTranscript)
    case failure(sessionID: UUID, Error)
    case diagnostic(sessionID: UUID?, String)
}

/// Owns the current adapter and loaded model while leaving session policy to the caller.
final class SpeechRecognitionRuntimeController: @unchecked Sendable {
    typealias EngineFactory = @Sendable (VoiceModelRuntime) throws -> any SpeechRecognitionEngine
    typealias EventHandler = @Sendable (SpeechRecognitionRuntimeEvent) -> Void

    private struct PrepareRequest: Equatable, Sendable {
        let path: URL
        let config: ASRConfig
        let runtime: VoiceModelRuntime
    }

    struct Snapshot {
        let engine: any SpeechRecognitionEngine
        let runtime: VoiceModelRuntime
        let loadedModelPath: URL?
        let loadedConfig: ASRConfig?
        let isPreparing: Bool
    }

    private enum PreparationState {
        case ready(any SpeechRecognitionEngine)
        case pending(
            task: Task<Void, Error>,
            generation: UUID,
            request: PrepareRequest,
            candidate: any SpeechRecognitionEngine,
            previous: any SpeechRecognitionEngine
        )
        case draining(task: Task<Void, Error>, generation: UUID)
        case start(
            task: Task<Void, Error>,
            generation: UUID,
            request: PrepareRequest,
            candidate: any SpeechRecognitionEngine,
            previous: any SpeechRecognitionEngine
        )
    }

    private let lock = NSLock()
    private let engineFactory: EngineFactory
    private let callbackBinding = ASRCallbackBinding()
    private var engine: any SpeechRecognitionEngine
    private var runtime: VoiceModelRuntime
    private var loadedModelPath: URL?
    private var loadedConfig: ASRConfig?
    private var prepareGeneration: UUID?
    private var prepareTask: Task<Void, Error>?
    private var pendingRequest: PrepareRequest?
    private var pendingEngine: (candidate: any SpeechRecognitionEngine, previous: any SpeechRecognitionEngine)?
    private var modelRemovalReservations: [String: UUID] = [:]

    init(
        initialEngine: any SpeechRecognitionEngine,
        initialRuntime: VoiceModelRuntime,
        engineFactory: @escaping EngineFactory
    ) {
        self.engine = initialEngine
        self.runtime = initialRuntime
        self.engineFactory = engineFactory
    }

    func prepare(
        modelAt path: URL,
        config: ASRConfig,
        runtime requestedRuntime: VoiceModelRuntime,
        sessionID: UUID?,
        isSessionCurrent: @escaping @Sendable () -> Bool,
        onEvent: @escaping EventHandler
    ) async throws {
        let request = PrepareRequest(path: path, config: config, runtime: requestedRuntime)

        while true {
            try Task.checkCancellation()
            guard isSessionCurrent() else { throw CancellationError() }
            let state = try withLock {
                guard modelRemovalReservations[request.config.modelID] == nil else {
                    throw ASREngineError.backendUnavailable(
                        "Speech model \(request.config.modelID) is being removed.")
                }
                return try preparationState(for: request)
            }
            switch state {
            case .ready:
                bindCallbacks(sessionID: sessionID, onEvent: onEvent)
                return
            case let .pending(task, generation, pendingRequest, _, _):
                guard pendingRequest == request else {
                    guard let pending = invalidatePendingPreparation(
                        generation: generation,
                        request: pendingRequest) else { continue }
                    pending.task.cancel()
                    _ = await pending.task.result
                    clearDrainedPreparation(generation: pending.generation)
                    await Task.yield()
                    continue
                }
                try await completePreparation(
                    task: task,
                    generation: generation,
                    request: request,
                    sessionID: sessionID,
                    isSessionCurrent: isSessionCurrent,
                    onEvent: onEvent)
                return
            case let .draining(task, generation):
                task.cancel()
                _ = await task.result
                clearDrainedPreparation(generation: generation)
                continue
            case let .start(task, generation, _, _, _):
                try await completePreparation(
                    task: task,
                    generation: generation,
                    request: request,
                    sessionID: sessionID,
                    isSessionCurrent: isSessionCurrent,
                    onEvent: onEvent)
                return
            }
        }
    }

    func currentEngine() -> any SpeechRecognitionEngine {
        withLock { engine }
    }

    func snapshot() -> Snapshot {
        withLock {
            Snapshot(
                engine: engine,
                runtime: runtime,
                loadedModelPath: loadedModelPath,
                loadedConfig: loadedConfig,
                isPreparing: prepareGeneration != nil)
        }
    }

    func cancelPreparationAndWait() async {
        let pending = invalidatePendingPreparation()
        guard let pending else { return }
        pending.task.cancel()
        // The warmup caller observes and reports any non-cancellation preparation failure.
        _ = await pending.task.result
        clearDrainedPreparation(generation: pending.generation)
    }

    func loadedModelID() -> String? {
        withLock { loadedConfig?.modelID }
    }

    func modelRemovalReservationsSnapshot() -> Set<String> {
        withLock { Set(modelRemovalReservations.keys) }
    }

    func bindCallbacks(sessionID: UUID?, onEvent: @escaping EventHandler) {
        withLock {
            bindCallbacksLocked(engine: engine, sessionID: sessionID, onEvent: onEvent)
        }
    }

    private func bindCallbacksLocked(
        engine currentEngine: any SpeechRecognitionEngine,
        sessionID: UUID?,
        onEvent: @escaping EventHandler
    ) {
        let generation = callbackBinding.bind(engine: currentEngine, sessionID: sessionID)
        let binding = callbackBinding
        currentEngine.onPartial = { [weak currentEngine] partial in
            guard let currentEngine,
                  let sessionID,
                  binding.accepts(
                    generation: generation,
                    sessionID: sessionID,
                    engine: currentEngine)
            else { return }
            onEvent(.partial(sessionID: sessionID, partial))
        }
        currentEngine.onFailure = { [weak currentEngine] error in
            guard let currentEngine,
                  let sessionID,
                  binding.accepts(
                    generation: generation,
                    sessionID: sessionID,
                    engine: currentEngine)
            else { return }
            onEvent(.failure(sessionID: sessionID, error))
        }
        currentEngine.onDiagnostic = { [weak currentEngine] diagnostic in
            guard let currentEngine,
                  binding.accepts(
                    generation: generation,
                    sessionID: sessionID,
                    engine: currentEngine)
            else { return }
            onEvent(.diagnostic(sessionID: sessionID, diagnostic))
        }
    }

    func invalidateCallbacks() {
        withLock { callbackBinding.invalidate() }
    }

    func reserveModelRemoval(
        modelID: String,
        token: UUID,
        sessionIsActive: Bool,
        sessionIsStarting: Bool
    ) throws {
        try withLock {
            guard prepareGeneration == nil else {
                throw ASREngineError.backendUnavailable(
                    "Wait for speech model preparation to finish before removing it.")
            }
            guard modelRemovalReservations[modelID] == nil else {
                throw ASREngineError.backendUnavailable("Speech model removal is already in progress.")
            }
            guard !sessionIsStarting else {
                throw ASREngineError.backendUnavailable("Wait for dictation startup to finish before removing a speech model.")
            }
            guard loadedConfig?.modelID != modelID || !sessionIsActive else {
                throw ASREngineError.backendUnavailable("Stop dictation before removing the active model.")
            }
            modelRemovalReservations[modelID] = token
        }
    }

    func endModelRemoval(modelID: String, token: UUID) {
        withLock {
            guard modelRemovalReservations[modelID] == token else { return }
            modelRemovalReservations.removeValue(forKey: modelID)
        }
    }

    func releaseModelForRemoval(modelID: String, token: UUID) throws -> Bool {
        try withLock {
            guard modelRemovalReservations[modelID] == token else {
                throw ASREngineError.backendUnavailable("Speech model removal reservation expired.")
            }
            guard prepareGeneration == nil else {
                throw ASREngineError.backendUnavailable(
                    "Wait for speech model preparation to finish before removing it.")
            }
            guard loadedConfig?.modelID == modelID else { return false }
            let replacement = try engineFactory(runtime)
            callbackBinding.invalidate()
            engine.releaseResources()
            engine = replacement
            loadedModelPath = nil
            loadedConfig = nil
            return true
        }
    }

    func unloadToDefault() throws {
        try withLock {
            guard prepareGeneration == nil else {
                throw ASREngineError.backendUnavailable(
                    "Wait for speech model preparation to finish before unloading it.")
            }
            let replacement = try engineFactory(.whisperCpp)
            callbackBinding.invalidate()
            engine.releaseResources()
            engine = replacement
            runtime = .whisperCpp
            loadedModelPath = nil
            loadedConfig = nil
        }
    }

    private func preparationState(for request: PrepareRequest) throws -> PreparationState {
        if loadedModelPath == request.path,
           loadedConfig == request.config,
           runtime == request.runtime {
            return .ready(engine)
        }
        if let task = prepareTask,
           let generation = prepareGeneration,
           let pendingEngine {
            guard let pendingRequest else {
                return .draining(task: task, generation: generation)
            }
            return .pending(
                task: task,
                generation: generation,
                request: pendingRequest,
                candidate: pendingEngine.candidate,
                previous: pendingEngine.previous)
        }

        let previous = engine
        let candidate = runtime == request.runtime ? engine : try engineFactory(request.runtime)
        let generation = UUID()
        let task = Task.detached(priority: .userInitiated) {
            try await candidate.prepare(modelAt: request.path, config: request.config)
            try Task.checkCancellation()
        }
        prepareGeneration = generation
        prepareTask = task
        pendingRequest = request
        pendingEngine = (candidate, previous)
        return .start(
            task: task,
            generation: generation,
            request: request,
            candidate: candidate,
            previous: previous)
    }

    private func completePreparation(
        task: Task<Void, Error>,
        generation: UUID,
        request: PrepareRequest,
        sessionID: UUID?,
        isSessionCurrent: @escaping @Sendable () -> Bool,
        onEvent: @escaping EventHandler
    ) async throws {
        do {
            try await task.value
            try Task.checkCancellation()
            guard isSessionCurrent() else { throw CancellationError() }
            try withLock {
                if loadedModelPath == request.path,
                   loadedConfig == request.config,
                   runtime == request.runtime {
                    bindCallbacksLocked(engine: engine, sessionID: sessionID, onEvent: onEvent)
                    return
                }
                guard pendingRequest == request,
                      prepareGeneration == generation,
                      let pendingEngine else {
                    throw CancellationError()
                }
                if pendingEngine.candidate !== pendingEngine.previous {
                    pendingEngine.previous.releaseResources()
                    engine = pendingEngine.candidate
                    runtime = request.runtime
                }
                loadedModelPath = request.path
                loadedConfig = request.config
                self.pendingEngine = nil
                self.pendingRequest = nil
                prepareTask = nil
                prepareGeneration = nil
                bindCallbacksLocked(engine: engine, sessionID: sessionID, onEvent: onEvent)
            }
        } catch {
            clearFailedPreparation(generation: generation, request: request)
            throw error
        }
    }

    private func clearFailedPreparation(generation: UUID, request: PrepareRequest) {
        let engineToRelease: (any SpeechRecognitionEngine)? = withLock {
            guard prepareGeneration == generation, pendingRequest == request else { return nil }
            let candidate = pendingEngine?.candidate
            pendingEngine = nil
            pendingRequest = nil
            prepareTask = nil
            prepareGeneration = nil
            if candidate === engine {
                loadedModelPath = nil
                loadedConfig = nil
                return candidate
            }
            return candidate
        }
        engineToRelease?.releaseResources()
    }

    private func invalidatePendingPreparation(
        generation expectedGeneration: UUID? = nil,
        request expectedRequest: PrepareRequest? = nil
    ) -> (task: Task<Void, Error>, generation: UUID)? {
        withLock {
            guard let task = prepareTask,
                  let generation = prepareGeneration,
                  pendingEngine != nil
            else { return nil }

            guard let request = pendingRequest else {
                guard expectedGeneration == nil, expectedRequest == nil else { return nil }
                return (task: task, generation: generation)
            }
            guard expectedGeneration.map({ $0 == generation }) ?? true,
                  expectedRequest.map({ $0 == request }) ?? true else { return nil }

            let drainingGeneration = UUID()
            prepareGeneration = drainingGeneration
            pendingRequest = nil
            return (task: task, generation: drainingGeneration)
        }
    }

    private func clearDrainedPreparation(generation: UUID) {
        let candidate = withLock { () -> (any SpeechRecognitionEngine)? in
            guard prepareGeneration == generation,
                  pendingRequest == nil,
                  let candidate = pendingEngine?.candidate else { return nil }

            prepareTask = nil
            prepareGeneration = nil
            pendingRequest = nil
            pendingEngine = nil
            if candidate === engine {
                loadedModelPath = nil
                loadedConfig = nil
            }
            return candidate
        }
        candidate?.releaseResources()
    }

    private func withLock<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }
}
