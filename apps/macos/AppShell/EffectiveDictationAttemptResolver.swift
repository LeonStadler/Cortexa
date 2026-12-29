import AIProcessingCore
import Foundation

/// Resolves the session-bound AI and speech provenance used to create a durable attempt snapshot.
struct EffectiveDictationAttemptResolver {
    typealias AIServiceProvider = (UUID) -> AIProcessingService?
    typealias ModelRevisionProvider = (SpeechModelArtifactResolution) throws -> String?
    typealias DiagnosticPublisher = (String) -> Void

    private let aiServiceProvider: AIServiceProvider
    private let modelRevisionProvider: ModelRevisionProvider
    private let publishDiagnostic: DiagnosticPublisher

    init(
        aiServiceProvider: @escaping AIServiceProvider,
        modelRevisionProvider: @escaping ModelRevisionProvider,
        publishDiagnostic: @escaping DiagnosticPublisher
    ) {
        self.aiServiceProvider = aiServiceProvider
        self.modelRevisionProvider = modelRevisionProvider
        self.publishDiagnostic = publishDiagnostic
    }

    func resolve(
        runtimeMode: DictationMode,
        sessionID: UUID,
        speechConfiguration: SpeechEngineConfigurationResult
    ) throws -> EffectiveDictationAttempt {
        let resolution = speechConfiguration.resolvedModel
        guard resolution.sessionID == sessionID else {
            throw CancellationError()
        }

        let options = resolution.options
        guard let aiService = aiServiceProvider(sessionID) else {
            throw DictationRuntimeError.invalidAudioPipeline
        }
        let aiModel = aiService.catalog().model(id: options.aiProcessing.selectedModelID)

        let modelRevision: String?
        do {
            modelRevision = try modelRevisionProvider(resolution.artifact)
        } catch {
            publishDiagnostic(
                "ASR model provenance could not be read; this attempt will record an unknown model revision: \(error.localizedDescription)")
            modelRevision = nil
        }

        return EffectiveDictationAttemptFactory().make(
            runtimeMode: runtimeMode,
            speechConfiguration: speechConfiguration,
            modelRevision: modelRevision,
            aiModel: aiModel)
    }
}
