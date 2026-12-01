import AIProcessingCore
import AudioCore
import XCTest
@testable import AppShellSupport

final class DictationTextDeliveryAdapterTests: XCTestCase {
    func testClipboardOnlyDeliveryUsesCurrentSessionOptions() async {
        var copiedText: String?
        let liveDeliveryCoordinator = LiveTextDeliveryCoordinator(
            insertionService: StreamingTextInsertionService())
        liveDeliveryCoordinator.begin(target: nil)
        let adapter = makeAdapter(
            options: makeOptions(deliveryMode: .clipboardOnly),
            liveDeliveryCoordinator: liveDeliveryCoordinator,
            copyTranscriptToClipboard: { copiedText = $0 })

        let outcome = await adapter.deliverFinalText("Gesichertes Transkript")

        XCTAssertEqual(outcome, .copiedToClipboard)
        XCTAssertEqual(copiedText, "Gesichertes Transkript")
        XCTAssertFalse(liveDeliveryCoordinator.state.isWaitingForTarget)
    }

    func testMissingSessionOptionsFailsWithoutClipboardSideEffect() async {
        var copiedText: String?
        let adapter = makeAdapter(
            options: nil,
            liveDeliveryCoordinator: LiveTextDeliveryCoordinator(
                insertionService: StreamingTextInsertionService()),
            copyTranscriptToClipboard: { copiedText = $0 })

        let outcome = await adapter.deliverFinalText("Gesichertes Transkript")

        XCTAssertEqual(outcome, .failed("Fehlende Diktat-Optionen."))
        XCTAssertNil(copiedText)
    }

    private func makeAdapter(
        options: DictationStartOptions?,
        liveDeliveryCoordinator: LiveTextDeliveryCoordinator,
        copyTranscriptToClipboard: @escaping (String) -> Void
    ) -> DictationTextDeliveryAdapter {
        DictationTextDeliveryAdapter(
            focusedTargetService: FocusedTextTargetService(),
            insertionService: StreamingTextInsertionService(),
            finalDeliveryService: FinalTranscriptDeliveryService(),
            liveDeliveryCoordinator: liveDeliveryCoordinator,
            currentOptions: { options },
            setWaitingForInsertionTarget: { liveDeliveryCoordinator.setWaitingForTarget($0) },
            updateLiveTarget: { liveDeliveryCoordinator.updateTarget($0) },
            copyTranscriptToClipboard: copyTranscriptToClipboard,
            isAccessibilityTrusted: { false },
            publishDiagnostic: { _ in },
            publishDebug: { _ in })
    }

    private func makeOptions(deliveryMode: FinalResultDeliveryMode) -> DictationStartOptions {
        DictationStartOptions(
            mode: .finalize,
            language: .german,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "test-provider",
            selectedVoiceModelID: "test-model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: deliveryMode,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration())
    }
}
