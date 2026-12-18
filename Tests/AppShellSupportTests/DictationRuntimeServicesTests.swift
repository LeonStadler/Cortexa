#if canImport(XCTest)
import AIProcessingCore
import ASRCore
import AVFoundation
import AudioCore
import DictationOrchestrationCore
import Foundation
import SnippetCore
import XCTest
import TextTargetMac
@testable import AppShellSupport

@MainActor
final class DictationRuntimeServicesTests: XCTestCase {
    func testLiveAINonRetryableProviderFailurePausesUntilSessionReset() {
        let coordinator = LiveAIResilienceCoordinator()
        let start = Date(timeIntervalSince1970: 1_000)
        coordinator.recordLiveOutcome(
            .httpFailure(text: "Rohtext", modelID: "remote", status: 401), at: start)
        XCTAssertFalse(coordinator.shouldAttemptLiveProcessing(at: start.addingTimeInterval(600)))
        coordinator.reset()
        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: start.addingTimeInterval(600)))
    }

    func testLiveAIStopsAfterThreeTransientFailuresWithoutSuccessUntilSessionReset() {
        let coordinator = LiveAIResilienceCoordinator()
        let start = Date(timeIntervalSince1970: 1_000)
        let failure = AIProcessingOutcome.httpFailure(text: "Rohtext", modelID: "remote", status: 429)
        XCTAssertFalse(coordinator.recordLiveOutcome(failure, at: start))
        XCTAssertFalse(coordinator.recordLiveOutcome(failure, at: start.addingTimeInterval(8)))
        XCTAssertTrue(coordinator.recordLiveOutcome(failure, at: start.addingTimeInterval(16)))
        XCTAssertFalse(coordinator.shouldAttemptLiveProcessing(at: start.addingTimeInterval(600)))
        coordinator.reset()
        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: start.addingTimeInterval(600)))
    }

    func testSuccessfulLiveAIResetsTransientFailureCount() {
        let coordinator = LiveAIResilienceCoordinator()
        let start = Date(timeIntervalSince1970: 1_000)
        let failure = AIProcessingOutcome.httpFailure(text: "Rohtext", modelID: "remote", status: 503)
        coordinator.recordLiveOutcome(failure, at: start)
        coordinator.recordLiveOutcome(failure, at: start.addingTimeInterval(8))
        coordinator.recordLiveOutcome(.processed(text: "Text", modelID: "remote"), at: start.addingTimeInterval(16))
        XCTAssertFalse(coordinator.recordLiveOutcome(failure, at: start.addingTimeInterval(17)))
        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: start.addingTimeInterval(25)))
    }

    func testLiveAIResilienceCoordinatorKeepsCooldownAndDiagnosticPolicy() {
        let coordinator = LiveAIResilienceCoordinator()
        let now = Date(timeIntervalSince1970: 1_000)
        let failure = AIProcessingOutcome.failedFallback(
            text: "Rohtext",
            modelID: "remote-model",
            reason: "network timeout"
        )

        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: now))
        coordinator.recordLiveOutcome(failure, at: now)
        XCTAssertFalse(coordinator.shouldAttemptLiveProcessing(at: now.addingTimeInterval(7)))
        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: now.addingTimeInterval(8)))

        XCTAssertTrue(coordinator.shouldEmitLiveFailureDiagnostic(message: "timeout", at: now))
        XCTAssertFalse(coordinator.shouldEmitLiveFailureDiagnostic(
            message: "timeout", at: now.addingTimeInterval(11)))
        XCTAssertTrue(coordinator.shouldEmitLiveFailureDiagnostic(
            message: "timeout", at: now.addingTimeInterval(12)))
        XCTAssertTrue(coordinator.shouldEmitLiveFailureDiagnostic(
            message: "different failure", at: now.addingTimeInterval(12)))

        coordinator.reset()

        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: now))
        XCTAssertTrue(coordinator.shouldEmitLiveFailureDiagnostic(message: "timeout", at: now))
        coordinator.recordLiveOutcome(
            .retryableFallback(text: "Rohtext", modelID: "remote-model", reason: "HTTP 429"), at: now)
        XCTAssertFalse(coordinator.shouldAttemptLiveProcessing(at: now.addingTimeInterval(7)))
        XCTAssertTrue(coordinator.shouldAttemptLiveProcessing(at: now.addingTimeInterval(8)))
    }

    func testAudioProcessingCoordinatorOwnsActivityAndPreprocessingLifecycle() {
        let coordinator = DictationAudioProcessingCoordinator()
        let configuration = AudioProcessingConfiguration(
            inputLevelCompensationEnabled: false,
            silenceRemovalEnabled: true,
            dynamicNormalizationEnabled: true,
            noiseSuppressionLevel: 1
        )
        let speechSamples = Array(repeating: Float(0.1), count: 160)

        let firstResult = coordinator.process(speechSamples, configuration: configuration)
        let secondResult = coordinator.process(speechSamples, configuration: configuration)

        XCTAssertEqual(firstResult?.wasSilenceSuppressed, false)
        XCTAssertEqual(secondResult?.wasSilenceSuppressed, false)
        XCTAssertLessThan(firstResult?.appliedGain ?? 1, 1)
        XCTAssertTrue(coordinator.activitySnapshot().isSpeechDetected)
        XCTAssertGreaterThan(coordinator.activitySnapshot().maximumRMS, 0)

        coordinator.reset()

        XCTAssertFalse(coordinator.activitySnapshot().isSpeechDetected)
        XCTAssertEqual(coordinator.activitySnapshot().maximumRMS, 0)
        XCTAssertEqual(
            coordinator.process(speechSamples, configuration: configuration)?.appliedGain,
            firstResult?.appliedGain
        )
    }

    func testStreamingPreservedPrefixLengthUsesCommonPrefixWithinMutableWindow() {
        let service = StreamingTextInsertionService()

        let preserved = service.streamingPreservedPrefixLength(
            previousText: "hello world",
            newText: "hello brave world",
            maximumMutableCharacterCount: 5
        )

        XCTAssertEqual(preserved, 6)
    }

    func testClipboardOnlyFinalDeliveryCopiesTextAndReturnsCopiedOutcome() async {
        let service = FinalTranscriptDeliveryService()
        var copiedText: String?
        var waitingStates: [Bool] = []
        var insertCalls = 0

        let outcome = await service.deliverFinalText(
            "Hallo Welt",
            currentOptions: makeOptions(
                deliveryMode: .clipboardOnly,
                mode: .finalize,
                simulateKeypresses: false,
                clipboardFallbackWhenNoTarget: false
            ),
            activeStreamingTarget: nil,
            sessionHadBoundTarget: false,
            isAccessibilityTrusted: { true },
            setWaitingForInsertionTarget: { waitingStates.append($0) },
            copyTranscriptToClipboard: { copiedText = $0 },
            insertFinalText: { _, _, _, _ in
                insertCalls += 1
                XCTFail("insertFinalText should not be called for clipboard-only delivery")
                return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
            },
            replaceLiveText: { _, _, _, _ in
                XCTFail("replaceLiveText should not be called for clipboard-only delivery")
                return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
            },
            publishDiagnostic: { _ in },
            publishFinalDeliveryMetrics: { _ in }
        )

        XCTAssertEqual(outcome, .copiedToClipboard)
        XCTAssertEqual(copiedText, "Hallo Welt")
        XCTAssertEqual(waitingStates, [false])
        XCTAssertEqual(insertCalls, 0)
    }

    func testStreamingFinalDeliveryReplacesLiveTextInsteadOfSimulatingAnotherInsertion() async {
        let service = FinalTranscriptDeliveryService()
        let target = LockedTextTarget(
            element: AXUIElementCreateSystemWide(),
            insertionLocation: 12,
            originalSelectedLength: 0,
            fallbackBundleIdentifier: "com.example.editor",
            prefersKeyboardInsertion: true,
            insertedLength: 14
        )
        var insertCalls = 0
        var replaceCalls = 0

        let outcome = await service.deliverFinalText(
            "Test 1, 2, 3",
            currentOptions: makeOptions(
                deliveryMode: .insert,
                mode: .streaming,
                simulateKeypresses: true,
                clipboardFallbackWhenNoTarget: false
            ),
            activeStreamingTarget: target,
            sessionHadBoundTarget: true,
            isAccessibilityTrusted: { true },
            setWaitingForInsertionTarget: { _ in },
            copyTranscriptToClipboard: { _ in },
            insertFinalText: { _, _, _, _ in
                insertCalls += 1
                return FinalInsertionMetrics(path: "simulatedKeypresses", clipboardRestoreScheduled: false, autoSent: false)
            },
            replaceLiveText: { text, receivedTarget, options, allowFallbackPaste in
                replaceCalls += 1
                XCTAssertEqual(text, "Test 1, 2, 3")
                XCTAssertEqual(receivedTarget.insertedLength, 14)
                XCTAssertTrue(options.simulateKeypresses)
                XCTAssertTrue(allowFallbackPaste)
                return FinalInsertionMetrics(path: "axValueSet", clipboardRestoreScheduled: false, autoSent: false)
            },
            publishDiagnostic: { _ in },
            publishFinalDeliveryMetrics: { _ in }
        )

        XCTAssertEqual(outcome, .inserted)
        XCTAssertEqual(replaceCalls, 1)
        XCTAssertEqual(insertCalls, 0)
    }

    func testFinalDeliveryMatrixUsesReplacementOnlyForLiveSessions() async {
        let service = FinalTranscriptDeliveryService()
        let target = makeTarget()

        for mode in [DictationMode.streaming, .finalize] {
            for simulateKeypresses in [false, true] {
                var insertCalls = 0
                var replaceCalls = 0
                let outcome = await service.deliverFinalText(
                    "final text",
                    currentOptions: makeOptions(
                        deliveryMode: .insert,
                        mode: mode,
                        simulateKeypresses: simulateKeypresses,
                        clipboardFallbackWhenNoTarget: false
                    ),
                    activeStreamingTarget: target,
                    sessionHadBoundTarget: true,
                    isAccessibilityTrusted: { true },
                    setWaitingForInsertionTarget: { _ in },
                    copyTranscriptToClipboard: { _ in },
                    insertFinalText: { _, _, _, _ in
                        insertCalls += 1
                        return FinalInsertionMetrics(
                            path: "insert", clipboardRestoreScheduled: false, autoSent: false)
                    },
                    replaceLiveText: { _, _, _, _ in
                        replaceCalls += 1
                        return FinalInsertionMetrics(
                            path: "replace", clipboardRestoreScheduled: false, autoSent: false)
                    },
                    publishDiagnostic: { _ in },
                    publishFinalDeliveryMetrics: { _ in }
                )

                XCTAssertEqual(outcome, .inserted)
                XCTAssertEqual(replaceCalls, mode == .streaming ? 1 : 0)
                XCTAssertEqual(insertCalls, mode == .finalize ? 1 : 0)
            }
        }
    }

    func testFinalDeliveryDoesNotResolveOrWaitForAnotherTargetAfterBoundTargetFails() async {
        let service = FinalTranscriptDeliveryService()
        let activeTarget = makeTarget()
        var replaceCalls = 0
        var copiedText: String?

        let outcome = await service.deliverFinalText(
            "final text",
            currentOptions: makeOptions(
                deliveryMode: .insert,
                mode: .streaming,
                simulateKeypresses: false,
                clipboardFallbackWhenNoTarget: true
            ),
            activeStreamingTarget: activeTarget,
            sessionHadBoundTarget: true,
            isAccessibilityTrusted: { true },
            setWaitingForInsertionTarget: { _ in },
            copyTranscriptToClipboard: { copiedText = $0 },
            insertFinalText: { _, _, _, _ in
                XCTFail("A different focus target must not be used automatically.")
                return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
            },
            replaceLiveText: { _, _, _, _ in
                replaceCalls += 1
                throw FocusUnavailableError()
            },
            publishDiagnostic: { _ in },
            publishFinalDeliveryMetrics: { _ in }
        )

        XCTAssertEqual(outcome, .copiedToClipboard)
        XCTAssertEqual(copiedText, "final text")
        XCTAssertEqual(replaceCalls, 1)
    }

    func testFinalDeliveryNoTargetMatrixKeepsTextSafeOrCopiesIt() async {
        let service = FinalTranscriptDeliveryService()

        for fallbackToClipboard in [false, true] {
            var copiedText: String?
            var waitingStates: [Bool] = []
            let outcome = await service.deliverFinalText(
                "final text",
                currentOptions: makeOptions(
                    deliveryMode: .insert,
                    mode: .finalize,
                    simulateKeypresses: false,
                    clipboardFallbackWhenNoTarget: fallbackToClipboard
                ),
                activeStreamingTarget: nil,
                sessionHadBoundTarget: false,
                isAccessibilityTrusted: { true },
                setWaitingForInsertionTarget: { waitingStates.append($0) },
                copyTranscriptToClipboard: { copiedText = $0 },
                insertFinalText: { _, _, _, _ in
                    XCTFail("No insertion should be attempted without a target.")
                    return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
                },
                replaceLiveText: { _, _, _, _ in
                    XCTFail("No replacement should be attempted without a target.")
                    return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
                },
                publishDiagnostic: { _ in },
                publishFinalDeliveryMetrics: { _ in }
            )

            XCTAssertEqual(
                outcome,
                fallbackToClipboard ? .copiedToClipboard : .historyOnlyNoTarget
            )
            XCTAssertEqual(copiedText, fallbackToClipboard ? "final text" : nil)
            XCTAssertEqual(waitingStates, [false])
        }
    }

    func testPreviouslyBoundButLostTargetIsNotTreatedAsNoTargetAtStartup() async {
        let service = FinalTranscriptDeliveryService()
        var copiedText: String?

        let outcome = await service.deliverFinalText(
            "final text",
            currentOptions: makeOptions(
                deliveryMode: .insert,
                mode: .streaming,
                simulateKeypresses: false,
                clipboardFallbackWhenNoTarget: false),
            activeStreamingTarget: nil,
            sessionHadBoundTarget: true,
            isAccessibilityTrusted: { true },
            setWaitingForInsertionTarget: { _ in },
            copyTranscriptToClipboard: { copiedText = $0 },
            insertFinalText: { _, _, _, _ in
                XCTFail("No replacement focus target may be used.")
                return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
            },
            replaceLiveText: { _, _, _, _ in
                XCTFail("No replacement focus target may be used.")
                return FinalInsertionMetrics(path: "unused", clipboardRestoreScheduled: false, autoSent: false)
            },
            publishDiagnostic: { _ in },
            publishFinalDeliveryMetrics: { _ in })

        XCTAssertEqual(outcome, .historyOnlyNoTarget)
        XCTAssertNil(copiedText)
    }

    func testKeyboardDeliveryRequiresTheSameFocusedAccessibilityElement() {
        let service = StreamingTextInsertionService()
        let expected = AXUIElementCreateSystemWide()
        let different = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)

        XCTAssertTrue(service.isFocusedElement(expected, currentFocusedElement: expected))
        XCTAssertFalse(service.isFocusedElement(expected, currentFocusedElement: different))
        XCTAssertFalse(service.isFocusedElement(expected, currentFocusedElement: nil))
    }

    func testPartialKeyboardInsertionNeverFallsBackToPastingTheWholeTranscript() {
        let service = StreamingTextInsertionService()
        var focusStates = [true, false, true]
        var postedChunks = 0

        func focusedTargetIsCurrent() -> Bool {
            guard !focusStates.isEmpty else { return true }
            return focusStates.removeFirst()
        }

        XCTAssertThrowsError(
            try service.postKeyboardTextChunks(
                Array(String(repeating: "x", count: 96).utf16),
                isTargetFocused: focusedTargetIsCurrent,
                postChunk: { _, markTextAsPossiblyPosted in
                    postedChunks += 1
                    markTextAsPossiblyPosted()
                }
            )) { error in
                XCTAssertFalse(service.mayAttemptPasteFallback(after: error))
            }

        XCTAssertEqual(postedChunks, 1)
        XCTAssertTrue(focusedTargetIsCurrent(), "Focus returned before the fallback decision.")
    }

    func testKeyboardEventCreationFailureBeforeAnyPostKeepsPasteFallbackAvailable() {
        let service = StreamingTextInsertionService()

        XCTAssertThrowsError(
            try service.postKeyboardTextChunks(
                Array("recoverable".utf16),
                isTargetFocused: { true },
                postChunk: { _, _ in
                    throw DictationRuntimeError.focusedElementUnavailable
                }
            )) { error in
                XCTAssertTrue(service.mayAttemptPasteFallback(after: error))
            }
    }

    func testInvalidFieldIdentityCannotReceiveOrReplaceText() {
        let target = makeTarget()
        XCTAssertFalse(target.isFocused)
        XCTAssertFalse(target.isUnchanged)
        XCTAssertThrowsError(try target.replacing("unsafe", allowPaste: true, restoreClipboard: true, preservingPrefixLength: 0))
    }

    func testAXReplacementUsesUTF16AndRejectsSplitCharacters() throws {
        let value = "👩‍💻e\u{301}A"
        let selection = (value as NSString).range(of: "A")
        let updated = try XCTUnwrap(TextReplacement(value: value, range: selection, text: "🚀"))
        XCTAssertEqual(updated.value, "👩‍💻e\u{301}🚀")
        XCTAssertEqual(updated.caret.location, updated.value.utf16.count)
        XCTAssertNil(TextReplacement(value: value, range: NSRange(location: 1, length: 1), text: "oops"))
        XCTAssertNil(TextReplacement(value: value, range: NSRange(location: 99, length: 0), text: "oops"))
    }

    func testStreamingPastePreservesOnlyIdenticalUTF16Prefix() throws {
        let value = "vor 👩‍💻 hello world danach"
        let inserted = (value as NSString).range(of: "👩‍💻 hello world")
        let patch = try XCTUnwrap(StreamingTextReplacement(
            value: value, insertedRange: inserted, text: "👩‍💻 hello brave world", requestedPrefix: 50))
        XCTAssertEqual((value as NSString).substring(with: patch.range), "world")
        XCTAssertEqual(patch.suffix, "brave world")
        XCTAssertNil(StreamingTextReplacement(value: value, insertedRange: NSRange(location: 5, length: 1),
                                               text: "x", requestedPrefix: 1))
    }

    func testKeyboardChunkBoundaryNeverSplitsSurrogatePairs() throws {
        let service = StreamingTextInsertionService()
        let text = String(repeating: "a", count: 47) + "🚀Ende"
        var posted = ""
        try service.postKeyboardTextChunks(Array(text.utf16), isTargetFocused: { true }) { chunk, mark in
            posted += String(decoding: chunk, as: UTF16.self)
            mark()
        }
        XCTAssertEqual(posted, text)
    }

    private func makeOptions(
        deliveryMode: FinalResultDeliveryMode,
        mode: DictationMode,
        simulateKeypresses: Bool,
        clipboardFallbackWhenNoTarget: Bool
    ) -> DictationStartOptions {
        DictationStartOptions(
            mode: mode,
            language: .german,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "test-provider",
            selectedVoiceModelID: "test-model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: deliveryMode,
            clipboardFallbackWhenNoTarget: clipboardFallbackWhenNoTarget,
            simulateKeypresses: simulateKeypresses,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration()
        )
    }

    private func makeTarget() -> LockedTextTarget {
        LockedTextTarget(
            element: AXUIElementCreateSystemWide(),
            insertionLocation: 12,
            originalSelectedLength: 0,
            fallbackBundleIdentifier: "com.example.editor",
            prefersKeyboardInsertion: true,
            insertedLength: 14
        )
    }
}

private struct FocusUnavailableError: Error {}
#endif
