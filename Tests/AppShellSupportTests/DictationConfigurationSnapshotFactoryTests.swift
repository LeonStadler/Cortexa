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
        let model = voiceModel(id: "fluid.phonon", providerID: "fluid")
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
            asrPrompt: "Fachbegriffe behalten",
            liveContextText: "Live-Kontext",
            finalContextText: "Final-Kontext")

        let snapshot = DictationConfigurationSnapshotFactory().make(from: input)

        XCTAssertEqual(snapshot.snapshotSchemaVersion, 3)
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
        XCTAssertEqual(snapshot.asrOptions.effectiveThreadCount, 6)
        XCTAssertEqual(snapshot.asrOptions.effectiveBeamSize, 4)
        XCTAssertEqual(snapshot.asrOptions.effectiveChunkMilliseconds, 720)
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
        XCTAssertEqual(snapshot.livePromptContext, "Live-Kontext")
        XCTAssertEqual(snapshot.finalPromptContext, "Final-Kontext")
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
        asrPrompt: String? = nil,
        liveContextText: String? = nil,
        finalContextText: String? = nil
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
                backend: .fluidAudio,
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
            asrPrompt: asrPrompt,
            liveContextText: liveContextText,
            finalContextText: finalContextText)
    }

    private func voiceModel(id: String, providerID: String) -> VoiceModelDescriptor {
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
            installState: .bundled)
    }
}
