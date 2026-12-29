import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

final class EffectiveDictationAttemptResolverTests: XCTestCase {
    func testSessionMismatchCancelsBeforeAnyDependencyLookup() {
        var lookupCount = 0
        let resolver = makeResolver(
            aiService: { _ in
                lookupCount += 1
                return AIProcessingService(providers: [])
            },
            modelRevision: { _ in
                lookupCount += 1
                return "revision"
            },
            diagnostic: { _ in })

        XCTAssertThrowsError(try resolver.resolve(
            runtimeMode: .streaming,
            sessionID: UUID(),
            speechConfiguration: makeSpeechConfiguration(
                sessionID: UUID(),
                selectedAIModelID: nil))) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(lookupCount, 0)
    }

    func testMissingSessionAIServiceThrowsPipelineErrorBeforeRevisionLookup() {
        var revisionLookupCount = 0
        let resolver = makeResolver(
            aiService: { _ in nil },
            modelRevision: { _ in
                revisionLookupCount += 1
                return "revision"
            },
            diagnostic: { _ in })
        let sessionID = UUID()

        XCTAssertThrowsError(try resolver.resolve(
            runtimeMode: .finalize,
            sessionID: sessionID,
            speechConfiguration: makeSpeechConfiguration(
                sessionID: sessionID,
                selectedAIModelID: nil))) { error in
            guard let runtimeError = error as? DictationRuntimeError,
                  case .invalidAudioPipeline = runtimeError else {
                return XCTFail("Expected invalidAudioPipeline, got \(error)")
            }
        }
        XCTAssertEqual(revisionLookupCount, 0)
    }

    func testUnreadableRevisionKeepsAttemptAndSelectedAIModelWithDiagnostic() throws {
        var diagnostics: [String] = []
        let aiModel = AIModelDescriptor(
            id: "fixture-model",
            displayName: "Fixture Model",
            providerKind: .remoteAPI,
            availability: .available,
            quickSettingsEligible: true)
        let resolver = makeResolver(
            aiService: { _ in AIProcessingService(providers: [FixtureAIProvider(model: aiModel)]) },
            modelRevision: { _ in throw RevisionReadError.unavailable },
            diagnostic: { diagnostics.append($0) })
        let sessionID = UUID()

        let attempt = try resolver.resolve(
            runtimeMode: .streaming,
            sessionID: sessionID,
            speechConfiguration: makeSpeechConfiguration(
                sessionID: sessionID,
                selectedAIModelID: aiModel.id))

        XCTAssertEqual(attempt.sessionID, sessionID)
        XCTAssertEqual(attempt.runtimeMode, .streaming)
        XCTAssertNil(attempt.configurationSnapshot.modelRevision)
        XCTAssertEqual(attempt.configurationSnapshot.aiModelID, aiModel.id)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertTrue(diagnostics[0].contains("unknown model revision"))
        XCTAssertTrue(diagnostics[0].contains(RevisionReadError.unavailable.localizedDescription))
    }

    private func makeResolver(
        aiService: @escaping EffectiveDictationAttemptResolver.AIServiceProvider,
        modelRevision: @escaping EffectiveDictationAttemptResolver.ModelRevisionProvider,
        diagnostic: @escaping EffectiveDictationAttemptResolver.DiagnosticPublisher
    ) -> EffectiveDictationAttemptResolver {
        EffectiveDictationAttemptResolver(
            aiServiceProvider: aiService,
            modelRevisionProvider: modelRevision,
            publishDiagnostic: diagnostic)
    }

    private func makeSpeechConfiguration(
        sessionID: UUID,
        selectedAIModelID: String?
    ) -> SpeechEngineConfigurationResult {
        let options = DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: "fixture-provider",
            selectedVoiceModelID: "fixture-asr-model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: true,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(
                enabled: selectedAIModelID != nil,
                selectedModelID: selectedAIModelID),
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
        let descriptor = LocalVoiceModelCatalog.model(id: "whisper.nano")!
        return SpeechEngineConfigurationResult(
            resolvedModel: SpeechModelRuntimeResolution(
                sessionID: sessionID,
                options: options,
                artifact: SpeechModelArtifactResolution(
                    modelDescriptor: descriptor,
                    modelFileName: "fixture.bin",
                    artifactURL: URL(fileURLWithPath: "/models/fixture.bin")),
                configurationPolicy: .whisperCLI,
                usesManagedRuntime: false,
                onPreparation: {}),
            asrConfiguration: ASRConfig(
                languageHint: "en",
                modelID: descriptor.id,
                latencyProfile: .streaming),
            didPrepareEngine: false)
    }
}

private struct FixtureAIProvider: AITextProcessingProviding {
    let model: AIModelDescriptor

    var providerID: String { model.providerID }
    var providerKind: AIProviderKind { model.providerKind }

    func models() -> [AIModelDescriptor] { [model] }

    func process(_ request: AIProcessingRequest, model: AIModelDescriptor) async throws -> String {
        request.text
    }
}

private enum RevisionReadError: LocalizedError {
    case unavailable

    var errorDescription: String? { "Fixture model revision is unavailable." }
}
