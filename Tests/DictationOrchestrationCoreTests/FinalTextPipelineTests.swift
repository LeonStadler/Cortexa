import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import SnippetCore
import XCTest

final class FinalTextPipelineTests: XCTestCase {
    func testFinalPipelineNormalizesAppliesSnippetsAndRemovesASRArtifactsBeforeAIBypass() async {
        let snippetMatcher = DefaultSnippetMatcher(rules: [
            SnippetRule(trigger: "cortexa", replacement: "Cortexa")
        ])
        let configuration = AIProcessingConfiguration(
            enabled: true,
            selectedModelID: nil,
            applyToFinalResult: false)

        let result = await FinalTextPipeline().process(
            text: "Hallo\n mein Name ist cortexa (music)",
            input: FinalTextPipelineInput(
                locale: Locale(identifier: "de-DE"),
                snippetMatcher: snippetMatcher,
                aiService: AIProcessingService(providers: []),
                configuration: configuration,
                context: nil,
                dictionaryTerms: [],
                aiDisabledReason: "Final AI processing is disabled for this attempt."))

        XCTAssertEqual(result.transcript, "Hallo mein Name ist Cortexa")
        XCTAssertEqual(
            result.outcome,
            .bypassed(
                text: "Hallo mein Name ist Cortexa",
                reason: "Final AI processing is disabled for this attempt."))
    }
}
