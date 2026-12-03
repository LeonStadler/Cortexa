import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import SnippetCore
import XCTest
@testable import AppShellSupport

@MainActor
final class DictationStartOptionsProviderTests: XCTestCase {
    func testProviderReadsLatestSettingsAndPreservesConfigurationGroups() {
        var settings = makeSettingsSnapshot(
            contextAwarenessMode: .liveAndFinal,
            streamingEnabled: true,
            finalResultDeliveryMode: .insert)
        var events: [String] = []
        let provider = DictationStartOptionsProvider(
            settingsSnapshot: {
                events.append("settings")
                return settings
            },
            focusedContextText: { maximumLength in
                events.append("context-\(maximumLength)")
                return "context-\(maximumLength)"
            },
            dictionaryHintPrompt: {
                events.append("dictionary-prompt")
                return "Preferred terms: Cortexa"
            })

        let first = provider.currentStartOptions()

        XCTAssertEqual(first.mode, .streaming)
        XCTAssertEqual(first.language, .german)
        XCTAssertEqual(first.finalResultDeliveryMode, .insert)
        XCTAssertEqual(first.asrInitialPrompt, "Preferred terms: Cortexa")
        XCTAssertEqual(first.dictionaryTerms, ["Cortexa", "Cortexa Docs"])
        XCTAssertEqual(first.liveContextText, "context-220")
        XCTAssertEqual(first.finalContextText, "context-600")
        XCTAssertTrue(first.aiProcessing.enabled)
        XCTAssertEqual(first.aiProcessing.selectedModelID, "provider/model")
        XCTAssertTrue(first.audioProcessing.silenceRemovalEnabled)
        XCTAssertEqual(first.soundFeedback, SoundFeedbackConfiguration(enabled: true, volume: 0.4))
        XCTAssertEqual(events, ["settings", "context-220", "context-600", "dictionary-prompt"])

        settings = makeSettingsSnapshot(
            contextAwarenessMode: .off,
            streamingEnabled: false,
            finalResultDeliveryMode: .clipboardOnly)
        events.removeAll()

        let second = provider.currentStartOptions()

        XCTAssertEqual(second.mode, .finalize)
        XCTAssertNil(second.liveContextText)
        XCTAssertNil(second.finalContextText)
        XCTAssertEqual(events, ["settings", "dictionary-prompt"])
    }

    func testProviderCapturesContextSynchronouslyOnlyForConfiguredMode() {
        let cases: [(ContextAwarenessMode, [Int], String?, String?)] = [
            (.off, [], nil, nil),
            (.liveOnly, [220], "context-220", nil),
            (.finalOnly, [600], nil, "context-600"),
            (.liveAndFinal, [220, 600], "context-220", "context-600"),
        ]

        for (mode, expectedLimits, expectedLive, expectedFinal) in cases {
            var events: [String] = []
            let provider = DictationStartOptionsProvider(
                settingsSnapshot: { self.makeSettingsSnapshot(
                    contextAwarenessMode: mode,
                    streamingEnabled: true,
                    finalResultDeliveryMode: .insert) },
                focusedContextText: { maximumLength in
                    events.append("context-\(maximumLength)")
                    return "context-\(maximumLength)"
                },
                dictionaryHintPrompt: {
                    events.append("dictionary-prompt")
                    return nil
                })

            let input = provider.sessionConfigurationInput()

            XCTAssertEqual(events, expectedLimits.map { "context-\($0)" } + ["dictionary-prompt"])
            XCTAssertEqual(input.liveContextText, expectedLive)
            XCTAssertEqual(input.finalContextText, expectedFinal)
        }
    }

    private func makeSettingsSnapshot(
        contextAwarenessMode: ContextAwarenessMode,
        streamingEnabled: Bool,
        finalResultDeliveryMode: FinalResultDeliveryMode
    ) -> SessionConfigurationSettingsSnapshot {
        SessionConfigurationSettingsSnapshot(
            streamingEnabled: streamingEnabled,
            selectedLanguage: .german,
            translationOutputMode: .english,
            performanceProfile: .accurate,
            selectedVoiceProviderID: LocalVoiceModelCatalog.defaultProviderID,
            selectedVoiceModelID: LocalVoiceModelCatalog.defaultModelID,
            voiceLanguageOverrides: [],
            voiceModels: [],
            installedVoiceModelFileNames: [],
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: finalResultDeliveryMode,
            clipboardFallbackWhenNoTarget: true,
            simulateKeypresses: true,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: true,
            muteMusicWhileDictating: true,
            dictionaryTerms: [
                DictionaryTerm(term: "Cortexa", category: .companyJargon, source: .manual),
                DictionaryTerm(term: "Cortexa Docs", category: .custom, source: .manual),
            ],
            contextAwarenessMode: contextAwarenessMode,
            aiProcessing: AIProcessingConfiguration(enabled: true, selectedModelID: "provider/model"),
            audioProcessing: AudioProcessingConfiguration(
                inputLevelCompensationEnabled: true,
                silenceRemovalEnabled: true,
                dynamicNormalizationEnabled: true,
                noiseSuppressionLevel: 0.5),
            soundFeedback: SoundFeedbackConfiguration(enabled: true, volume: 0.4))
    }
}
