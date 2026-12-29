import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import JobPersistence
import SnippetCore
import XCTest
@testable import AppShellSupport

final class DictationConfigurationSnapshotFactoryTests: XCTestCase {
    func testSnapshotPreservesEffectiveRuntimeAndUserConfiguration() throws {
        let snippetID = UUID()
        let model = voiceModel(id: "fluid.phonon", providerID: "fluid", runtimeID: "fluidAudio")
        let aiModel = AIModelDescriptor(
            id: "groq::llama",
            providerID: "groq",
            requestModelID: "llama-3.3",
            displayName: "Llama",
            providerKind: .remoteAPI,
            availability: .available,
            quickSettingsEligible: true)
        let input = makeInput(
            voiceModel: model,
            modelRevision: "phonon-revision-8",
            aiModel: aiModel,
            snippetRules: [SnippetRule(
                id: snippetID,
                trigger: "addr",
                replacement: "Wien",
                caseSensitive: true,
                localeIdentifier: "de-AT")],
            dictionaryTerms: ["Cortexa", "NeMo"],
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: true,
                silenceRemovalEnabled: true,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0.7),
            aiProcessing: AIProcessingConfiguration(
                enabled: true,
                selectedModelID: aiModel.id,
                applyDuringLiveInsertion: true,
                applyToFinalResult: false,
                revisionGoal: .adjustTone,
                formattingMode: .email,
                style: .friendlyConfident,
                salutation: .formal,
                cleanupEnabled: false,
                cleanupIntensity: 0.8,
                toneAdjustmentEnabled: true,
                salutationAdjustmentEnabled: true,
                formatAdaptationEnabled: true),
            asrPrompt: "Fachbegriffe behalten")

        let snapshot = DictationConfigurationSnapshotFactory().make(from: input)

        XCTAssertEqual(snapshot.snapshotSchemaVersion, 4)
        XCTAssertEqual(snapshot.pipelineVersion, 1)
        XCTAssertEqual(snapshot.modelProviderID, "fluid")
        XCTAssertEqual(snapshot.modelID, "fluid.phonon")
        XCTAssertEqual(snapshot.modelRevision, "phonon-revision-8")
        XCTAssertEqual(snapshot.languageCode, "de-AT")
        XCTAssertTrue(snapshot.translationEnabled)
        XCTAssertEqual(snapshot.preprocessingVersion, 1)
        XCTAssertEqual(snapshot.audioProcessing.inputLevelCompensationEnabled, true)
        XCTAssertEqual(snapshot.audioProcessing.silenceRemovalEnabled, true)
        XCTAssertEqual(snapshot.audioProcessing.dynamicNormalizationEnabled, false)
        XCTAssertEqual(snapshot.audioProcessing.noiseSuppressionLevel, 0.7)
        XCTAssertEqual(snapshot.asrOptions.effectiveLatencyProfile, "quality")
        XCTAssertEqual(snapshot.asrOptions.effectiveThreadCount, 0)
        XCTAssertEqual(snapshot.asrOptions.effectiveBeamSize, 0)
        XCTAssertEqual(snapshot.asrOptions.effectiveChunkMilliseconds, 0)
        XCTAssertNil(snapshot.asrOptions.whisperDecodingOptions)
        XCTAssertEqual(snapshot.asrOptions.maximumRecordingDurationSeconds, 1800)
        XCTAssertEqual(snapshot.aiProviderID, "groq")
        XCTAssertEqual(snapshot.aiModelID, "groq::llama")
        XCTAssertEqual(snapshot.snippetRules, [SnapshotSnippetRule(
            id: snippetID,
            trigger: "addr",
            replacement: "Wien",
            caseSensitive: true,
            localeIdentifier: "de-AT")])
        XCTAssertEqual(snapshot.dictionaryTerms, ["Cortexa", "NeMo"])
        XCTAssertEqual(snapshot.aiOptions.enabled, true)
        XCTAssertEqual(snapshot.aiOptions.applyDuringLiveInsertion, true)
        XCTAssertEqual(snapshot.aiOptions.applyToFinalResult, false)
        XCTAssertEqual(snapshot.aiOptions.revisionGoal, AIRevisionGoal.adjustTone.rawValue)
        XCTAssertEqual(snapshot.aiOptions.formattingMode, AIFormattingMode.email.rawValue)
        XCTAssertEqual(snapshot.aiOptions.writingStyle, AIWritingStyle.friendlyConfident.rawValue)
        XCTAssertEqual(snapshot.aiOptions.salutation, AISalutation.formal.rawValue)
        XCTAssertEqual(snapshot.aiOptions.cleanupEnabled, false)
        XCTAssertEqual(snapshot.aiOptions.cleanupIntensity, 0.8)
        XCTAssertEqual(snapshot.aiOptions.toneAdjustmentEnabled, true)
        XCTAssertEqual(snapshot.aiOptions.salutationAdjustmentEnabled, true)
        XCTAssertEqual(snapshot.aiOptions.formatAdaptationEnabled, true)
        XCTAssertEqual(snapshot.asrPrompt, "Fachbegriffe behalten")
    }

    func testSnapshotUsesExplicitFallbackModelIdentityAndAllowsMissingAIModel() {
        let input = makeInput(voiceModel: nil, modelRevision: nil, aiModel: nil)

        let snapshot = DictationConfigurationSnapshotFactory().make(from: input)

        XCTAssertEqual(snapshot.modelProviderID, "selected-provider")
        XCTAssertEqual(snapshot.modelID, "selected-model")
        XCTAssertNil(snapshot.modelRevision)
        XCTAssertNil(snapshot.aiProviderID)
        XCTAssertNil(snapshot.aiModelID)
        XCTAssertFalse(snapshot.translationEnabled)
    }

    func testEffectiveAttemptSnapshotUsesResolvedFallbackModelAndConfiguration() throws {
        let sessionID = UUID()
        let options = DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: "requested-provider",
            selectedVoiceModelID: "unavailable-requested-model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: "private-live-context",
            finalContextText: "private-final-context",
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
        let resolvedModel = voiceModel(
            id: "whisper.base",
            providerID: "whisper-cpp",
            runtimeID: "whisper.cpp")
        let resolution = SpeechModelRuntimeResolution(
            sessionID: sessionID,
            options: options,
            artifact: SpeechModelArtifactResolution(
                modelDescriptor: resolvedModel,
                modelFileName: "ggml-base.bin",
                artifactURL: URL(fileURLWithPath: "/models/ggml-base.bin")),
            configurationPolicy: .whisperCLI,
            usesManagedRuntime: false,
            onPreparation: {})
        let engineConfiguration = SpeechEngineConfigurationResult(
            resolvedModel: resolution,
            asrConfiguration: ASRConfig(
                languageHint: "en",
                initialPrompt: nil,
                translationMode: .toEnglish,
                modelID: "whisper.base",
                latencyProfile: .quality,
                threadCount: 6,
                beamSize: 4,
                chunkMilliseconds: 720),
            didPrepareEngine: true)

        let attempt = EffectiveDictationAttemptFactory().make(
            runtimeMode: .finalize,
            speechConfiguration: engineConfiguration,
            modelRevision: "fallback-revision-3",
            aiModel: nil)

        XCTAssertEqual(attempt.sessionID, sessionID)
        XCTAssertEqual(attempt.configurationSnapshot.modelProviderID, "whisper-cpp")
        XCTAssertEqual(attempt.configurationSnapshot.modelID, "whisper.base")
        XCTAssertEqual(attempt.configurationSnapshot.modelRevision, "fallback-revision-3")
        XCTAssertTrue(attempt.configurationSnapshot.translationEnabled)
        XCTAssertEqual(
            attempt.configurationSnapshot.asrOptions.whisperDecodingOptions,
            SnapshotWhisperDecodingOptions(threadCount: 6, beamSize: 4, chunkMilliseconds: 720))
        let serializedSnapshot = String(
            data: try JSONEncoder().encode(attempt.configurationSnapshot),
            encoding: .utf8)
        XCTAssertFalse(serializedSnapshot?.contains("private-live-context") ?? true)
        XCTAssertFalse(serializedSnapshot?.contains("private-final-context") ?? true)
    }

    func testV4WhisperSnapshotKeepsDecoderTuningOutOfNeutralFields() throws {
        let whisperModel = voiceModel(
            id: "whisper.base",
            providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: nil)
        let snapshot = DictationConfigurationSnapshotFactory().make(
            from: makeInput(voiceModel: whisperModel))

        XCTAssertEqual(snapshot.snapshotSchemaVersion, 4)
        XCTAssertEqual(snapshot.asrOptions.effectiveThreadCount, 0)
        XCTAssertEqual(snapshot.asrOptions.effectiveBeamSize, 0)
        XCTAssertEqual(snapshot.asrOptions.effectiveChunkMilliseconds, 0)
        XCTAssertEqual(
            snapshot.asrOptions.whisperDecodingOptions,
            SnapshotWhisperDecodingOptions(threadCount: 6, beamSize: 4, chunkMilliseconds: 720))
        let roundTrip = try JSONDecoder().decode(
            DictationConfigurationSnapshot.self,
            from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(roundTrip, snapshot)

        let configuration = try SnapshotASRConfigurationResolver().resolve(
            snapshot: snapshot,
            modelDescriptor: whisperModel)
        XCTAssertEqual(configuration.whisperDecodingOptions?.threadCount, 6)
        XCTAssertEqual(configuration.whisperDecodingOptions?.beamSize, 4)
        XCTAssertEqual(configuration.whisperDecodingOptions?.chunkMilliseconds, 720)
    }

    func testV3WhisperSnapshotRetainsFlattenedDecoderTuningForReprocessing() throws {
        let whisperModel = voiceModel(
            id: "whisper.base",
            providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: nil)
        let currentSnapshot = DictationConfigurationSnapshotFactory().make(
            from: makeInput(voiceModel: whisperModel))
        let encoded = try JSONEncoder().encode(currentSnapshot)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["snapshotSchemaVersion"] = 3
        var asrOptions = try XCTUnwrap(object["asrOptions"] as? [String: Any])
        asrOptions["effectiveThreadCount"] = 5
        asrOptions["effectiveBeamSize"] = 7
        asrOptions["effectiveChunkMilliseconds"] = 880
        asrOptions.removeValue(forKey: "whisperDecodingOptions")
        object["asrOptions"] = asrOptions
        let legacySnapshot = try JSONDecoder().decode(
            DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))

        let configuration = try SnapshotASRConfigurationResolver().resolve(
            snapshot: legacySnapshot,
            modelDescriptor: whisperModel)

        XCTAssertEqual(configuration.whisperDecodingOptions?.threadCount, 5)
        XCTAssertEqual(configuration.whisperDecodingOptions?.beamSize, 7)
        XCTAssertEqual(configuration.whisperDecodingOptions?.chunkMilliseconds, 880)
    }

    func testV4WhisperSnapshotWithoutRuntimeOptionsIsRejected() throws {
        let whisperModel = voiceModel(
            id: "whisper.base",
            providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: nil)
        let currentSnapshot = DictationConfigurationSnapshotFactory().make(
            from: makeInput(voiceModel: whisperModel))
        let encoded = try JSONEncoder().encode(currentSnapshot)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var asrOptions = try XCTUnwrap(object["asrOptions"] as? [String: Any])
        asrOptions.removeValue(forKey: "whisperDecodingOptions")
        object["asrOptions"] = asrOptions
        let snapshot = try JSONDecoder().decode(
            DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))

        XCTAssertThrowsError(try SnapshotASRConfigurationResolver().resolve(
            snapshot: snapshot,
            modelDescriptor: whisperModel)) { error in
                XCTAssertEqual(
                    error as? JobPersistenceError,
                    .invalidData("Der gespeicherte Whisper-Konfigurationssnapshot enthält keine Decoderoptionen."))
            }
    }

    func testReprocessingRejectsUnsupportedSnapshotVersions() throws {
        let whisperModel = voiceModel(
            id: "whisper.base",
            providerID: VoiceProviderID.whisperCpp.rawValue,
            runtimeID: nil)
        let currentSnapshot = DictationConfigurationSnapshotFactory().make(
            from: makeInput(voiceModel: whisperModel))
        let encoded = try JSONEncoder().encode(currentSnapshot)
        let encodedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])

        for unsupportedVersion in [-1, 0, 5] {
            var object = encodedObject
            object["snapshotSchemaVersion"] = unsupportedVersion
            let snapshot = try JSONDecoder().decode(
                DictationConfigurationSnapshot.self,
                from: JSONSerialization.data(withJSONObject: object))

            XCTAssertThrowsError(try SnapshotASRConfigurationResolver().resolve(
                snapshot: snapshot,
                modelDescriptor: whisperModel)) { error in
                    XCTAssertEqual(
                        error as? JobPersistenceError,
                        .invalidData(
                            "Der gespeicherte Konfigurationssnapshot verwendet eine nicht unterstützte Version (\(unsupportedVersion))."))
                }
        }
    }

    func testV4NonWhisperSnapshotDoesNotApplyLegacyDecoderFields() throws {
        let fluidModel = voiceModel(
            id: "fluid.phonon",
            providerID: "fluid",
            runtimeID: "fluidAudio")
        let currentSnapshot = DictationConfigurationSnapshotFactory().make(
            from: makeInput(voiceModel: fluidModel))
        let encoded = try JSONEncoder().encode(currentSnapshot)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var asrOptions = try XCTUnwrap(object["asrOptions"] as? [String: Any])
        asrOptions["effectiveThreadCount"] = 5
        asrOptions["effectiveBeamSize"] = 7
        asrOptions["effectiveChunkMilliseconds"] = 880
        asrOptions["whisperDecodingOptions"] = [
            "threadCount": 3,
            "beamSize": 9,
            "chunkMilliseconds": 920
        ]
        object["asrOptions"] = asrOptions
        let snapshot = try JSONDecoder().decode(
            DictationConfigurationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))

        let configuration = try SnapshotASRConfigurationResolver().resolve(
            snapshot: snapshot,
            modelDescriptor: fluidModel)

        XCTAssertNil(configuration.whisperDecodingOptions)
    }

    private func makeInput(
        voiceModel: VoiceModelDescriptor?,
        modelRevision: String? = "revision-1",
        aiModel: AIModelDescriptor? = nil,
        snippetRules: [SnippetRule] = [],
        dictionaryTerms: [String] = [],
        audioProcessing: AudioProcessingConfiguration = AudioProcessingConfiguration(),
        aiProcessing: AIProcessingConfiguration = AIProcessingConfiguration(
            enabled: false,
            selectedModelID: nil),
        asrPrompt: String? = nil
    ) -> DictationConfigurationSnapshotInput {
        DictationConfigurationSnapshotInput(
            selectedVoiceProviderID: "selected-provider",
            selectedVoiceModelID: "selected-model",
            voiceModel: voiceModel,
            modelRevision: modelRevision,
            languageCode: "de-AT",
            asrConfig: ASRConfig(
                languageHint: "de-AT",
                translationMode: voiceModel == nil ? .original : .toEnglish,
                modelID: "effective-file.bin",
                maximumRecordingDurationSeconds: 1800,
                latencyProfile: .quality,
                threadCount: 6,
                beamSize: 4,
                chunkMilliseconds: 720),
            audioProcessing: audioProcessing,
            snippetRules: snippetRules,
            dictionaryTerms: dictionaryTerms,
            aiProcessing: aiProcessing,
            aiModel: aiModel,
            asrPrompt: asrPrompt)
    }

    private func voiceModel(
        id: String,
        providerID: String,
        runtimeID: String?
    ) -> VoiceModelDescriptor {
        VoiceModelDescriptor(
            id: id,
            providerID: providerID,
            displayName: id,
            languageCode: "de",
            languageScope: .multilingual,
            supportsTranslationToEnglish: true,
            speedScore: 5,
            accuracyScore: 5,
            sizeLabel: "test",
            installState: .bundled,
            runtimeID: runtimeID)
    }
}
