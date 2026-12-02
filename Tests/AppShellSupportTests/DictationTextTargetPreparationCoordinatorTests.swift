import AIProcessingCore
import ASRCore
import ApplicationServices
import AudioCore
import Foundation
import SessionCore
import SnippetCore
import XCTest
@testable import AppShellSupport

final class DictationTextTargetPreparationCoordinatorTests: XCTestCase {
    func testCapturedFocusedTargetIsBoundBeforeAnyFallbackResolution() throws {
        let sessionID = UUID()
        let target = makeTarget()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(
            capturedTarget: target,
            resolvedTarget: makeTarget(),
            trace: trace)

        try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .streaming, deliveryMode: .insert),
            accessibilityGranted: true)

        XCTAssertEqual(trace.events, ["capture", "bind:target"])
    }

    func testFallbackResolutionRunsWhenFocusedTargetCaptureFails() throws {
        let sessionID = UUID()
        let target = makeTarget()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(
            capturedTarget: nil,
            resolvedTarget: target,
            trace: trace)

        try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .streaming, deliveryMode: .insert),
            accessibilityGranted: true)

        XCTAssertEqual(trace.events, ["capture", "resolve", "bind:target"])
    }

    func testMissingTargetPublishesDiagnosticAndSchedulesRetryAfterBinding() throws {
        let sessionID = UUID()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(capturedTarget: nil, resolvedTarget: nil, trace: trace)

        try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .streaming, deliveryMode: .insert),
            accessibilityGranted: true)

        XCTAssertEqual(
            trace.events,
            ["capture", "resolve", "bind:none", "diagnostic", "retry"])
        XCTAssertEqual(
            trace.diagnostics,
            ["Kein Textfeld aktiv. Das Diktat startet trotzdem und wartet auf ein fokussiertes Ziel."])
    }

    func testMissingAccessibilityClearsTargetWithoutDirectInsertionDiagnostic() throws {
        let sessionID = UUID()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(
            capturedTarget: nil,
            resolvedTarget: nil,
            trace: trace)

        try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .finalize, deliveryMode: .clipboardOnly),
            accessibilityGranted: false)

        XCTAssertEqual(trace.events, ["clear"])
        XCTAssertTrue(trace.diagnostics.isEmpty)
    }

    func testMissingAccessibilityClearsTargetAndExplainsDirectInsertionRestriction() throws {
        let sessionID = UUID()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(
            capturedTarget: nil,
            resolvedTarget: nil,
            trace: trace)

        try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .finalize, deliveryMode: .insert),
            accessibilityGranted: false)

        XCTAssertEqual(trace.events, ["clear", "diagnostic"])
        XCTAssertEqual(
            trace.diagnostics,
            ["Bedienungshilfen fehlen. Das Diktat läuft im eingeschränkten Modus ohne direktes Einfügen."])
    }

    func testStaleSessionCannotBindTargetOrScheduleRetry() {
        let sessionID = UUID()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(
            capturedTarget: nil,
            resolvedTarget: nil,
            trace: trace,
            bindTarget: { _, _ in
                trace.record("stale-bind")
                return false
            })

        XCTAssertThrowsError(try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .streaming, deliveryMode: .insert),
            accessibilityGranted: true)) { error in
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(trace.events, ["capture", "resolve", "stale-bind"])
        XCTAssertTrue(trace.diagnostics.isEmpty)
    }

    func testStaleSessionCannotClearTargetWithoutAccessibility() {
        let sessionID = UUID()
        let trace = TextTargetPreparationTrace()
        let coordinator = makeCoordinator(
            capturedTarget: nil,
            resolvedTarget: nil,
            trace: trace,
            clearTarget: { _ in
                trace.record("stale-clear")
                return false
            })

        XCTAssertThrowsError(try coordinator.prepare(
            sessionID: sessionID,
            options: makeOptions(mode: .streaming, deliveryMode: .insert),
            accessibilityGranted: false)) { error in
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(trace.events, ["stale-clear"])
        XCTAssertTrue(trace.diagnostics.isEmpty)
    }

    private func makeCoordinator(
        capturedTarget: LockedTextTarget?,
        resolvedTarget: LockedTextTarget?,
        trace: TextTargetPreparationTrace,
        bindTarget: ((LockedTextTarget?, UUID) -> Bool)? = nil,
        clearTarget: ((UUID) -> Bool)? = nil
    ) -> DictationTextTargetPreparationCoordinator {
        DictationTextTargetPreparationCoordinator(
            operations: DictationTextTargetPreparationOperations(
                captureFocusedTarget: {
                    trace.record("capture")
                    return capturedTarget
                },
                resolveAvailableTarget: {
                    trace.record("resolve")
                    return resolvedTarget
                },
                bindTarget: bindTarget ?? { target, _ in
                    trace.record(target == nil ? "bind:none" : "bind:target")
                    return true
                },
                clearTarget: clearTarget ?? { _ in
                    trace.record("clear")
                    return true
                },
                publishDiagnostic: { message in
                    trace.record("diagnostic")
                    trace.recordDiagnostic(message)
                },
                schedulePendingTargetRetry: {
                    trace.record("retry")
                }))
    }

    private func makeOptions(
        mode: DictationMode,
        deliveryMode: FinalResultDeliveryMode
    ) -> DictationStartOptions {
        DictationStartOptions(
            mode: mode,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: "provider",
            selectedVoiceModelID: "model",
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

    private func makeTarget() -> LockedTextTarget {
        LockedTextTarget(
            element: AXUIElementCreateSystemWide(),
            insertionLocation: 0,
            originalSelectedLength: 0,
            fallbackBundleIdentifier: "com.example.editor",
            prefersKeyboardInsertion: false,
            insertedLength: 0)
    }
}

private final class TextTargetPreparationTrace {
    private(set) var events: [String] = []
    private(set) var diagnostics: [String] = []

    func record(_ event: String) {
        events.append(event)
    }

    func recordDiagnostic(_ diagnostic: String) {
        diagnostics.append(diagnostic)
    }
}
