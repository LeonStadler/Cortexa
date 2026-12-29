import ASRCore
import Foundation

struct DictationSpeechSessionPreparationOperations {
    let resolveModel: (DictationStartOptions, UUID) async throws -> SpeechModelRuntimeResolution
    let ensureStartTaskActive: (UUID) throws -> Void
    let acceptResolvedMode: (UUID, DictationMode) throws -> Void
    let configureEngine: (SpeechModelRuntimeResolution, DictationMode, UUID) async throws -> SpeechEngineConfigurationResult
    let makeAttempt: (DictationMode, UUID, SpeechEngineConfigurationResult) throws -> EffectiveDictationAttempt
}

/// Resolves the model first, then derives and prepares the mode from that model's actual capabilities.
struct DictationSpeechSessionPreparationCoordinator {
    private let configurationResolver: SpeechRuntimeConfigurationResolver
    private let operations: DictationSpeechSessionPreparationOperations

    init(
        configurationResolver: SpeechRuntimeConfigurationResolver,
        operations: DictationSpeechSessionPreparationOperations
    ) {
        self.configurationResolver = configurationResolver
        self.operations = operations
    }

    func prepare(
        options: DictationStartOptions,
        sessionID: UUID,
        accessibilityGranted: Bool
    ) async throws -> EffectiveDictationAttempt {
        let resolvedModel = try await operations.resolveModel(options, sessionID)
        guard resolvedModel.sessionID == sessionID else { throw CancellationError() }
        try operations.ensureStartTaskActive(sessionID)

        let effectiveMode = configurationResolver.effectiveMode(
            requestedMode: options.mode,
            model: resolvedModel.artifact.modelDescriptor,
            accessibilityGranted: accessibilityGranted)
        try operations.acceptResolvedMode(sessionID, effectiveMode)

        let speechConfiguration = try await operations.configureEngine(
            resolvedModel,
            effectiveMode,
            sessionID)
        try operations.ensureStartTaskActive(sessionID)
        guard speechConfiguration.resolvedModel.sessionID == sessionID,
              speechConfiguration.resolvedModel.artifact == resolvedModel.artifact
        else {
            throw CancellationError()
        }

        let attempt = try operations.makeAttempt(effectiveMode, sessionID, speechConfiguration)
        guard attempt.sessionID == sessionID,
              attempt.runtimeMode == effectiveMode,
              attempt.speechConfiguration.resolvedModel.artifact == resolvedModel.artifact
        else {
            throw CancellationError()
        }
        return attempt
    }
}
