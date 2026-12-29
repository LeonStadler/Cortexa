#if canImport(XCTest)
import AIProcessingCore
import ASRCore
import AudioCore
import AppKit
import Foundation
import SnippetCore
import XCTest
@testable import AppShellSupport

@MainActor
final class SessionEntryControllerTests: XCTestCase {
    func testHoldShortcutStartsAndStopsWhenHoldModeIsEnabled() async {
        let runtime = AppShellTestDictationRuntime()
        var refreshCount = 0
        var sessionActive = false
        var audits: [String] = []
        let controller = makeController(
            dictationRuntime: runtime,
            refreshPermissionStates: { refreshCount += 1 },
            appendAudit: { audits.append($0) },
            appendDiagnostic: { _ in },
            isSessionActive: { sessionActive },
            holdToDictateEnabled: { true }
        )

        controller.handleHoldShortcutPressed()
        sessionActive = true
        controller.handleHoldShortcutReleased()

        let commandsCompleted = await eventually { runtime.toggleCalls.count == 2 }
        XCTAssertTrue(commandsCompleted)
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(runtime.toggleCalls.count, 2)
        XCTAssertEqual(runtime.startCalls.count, 0)
        XCTAssertEqual(audits.first, "hotkey.hold.press recordingStatus=idle")
        XCTAssertEqual(audits.last, "hotkey.hold.release recordingStatus=idle")
    }

    func testResetHoldSessionActivePreventsReleaseToggle() async {
        let runtime = AppShellTestDictationRuntime()
        var sessionActive = false
        let controller = makeController(
            dictationRuntime: runtime,
            isSessionActive: { sessionActive },
            holdToDictateEnabled: { true }
        )

        controller.handleHoldShortcutPressed()
        controller.resetHoldSessionActive()
        sessionActive = true
        controller.handleHoldShortcutReleased()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertEqual(runtime.toggleCalls.count, 1)
    }

    func testToggleTranscriptionFromUIStopsAnActiveSession() async {
        let runtime = AppShellTestDictationRuntime()
        let sessionActive = true
        var audits: [String] = []
        let controller = makeController(
            dictationRuntime: runtime,
            appendAudit: { audits.append($0) },
            isSessionActive: { sessionActive },
            holdToDictateEnabled: { false }
        )

        controller.toggleTranscriptionFromUI()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertEqual(runtime.toggleCalls.count, 1)
        XCTAssertEqual(runtime.startCalls.count, 0)
        XCTAssertEqual(audits, ["session.toggle stop"])
    }

    func testToggleTranscriptionFromMenuBarStartsRuntimeWhenDirectInsertionIsUnavailable() async {
        let runtime = AppShellTestDictationRuntime()
        var refreshCount = 0
        var audits: [String] = []
        let controller = makeController(
            dictationRuntime: runtime,
            refreshPermissionStates: { refreshCount += 1 },
            appendAudit: { audits.append($0) }
        )

        controller.toggleTranscriptionFromMenuBar()

        let commandCompleted = await eventually { runtime.startCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(runtime.startCalls.count, 1)
        XCTAssertEqual(runtime.toggleCalls.count, 0)
        XCTAssertTrue(audits.first?.hasPrefix("session.toggle.menuBar start mode=") == true)
    }

    func testToggleTranscriptionFromMenuBarStopsAnActiveSession() async {
        let runtime = AppShellTestDictationRuntime()
        let sessionActive = true
        var refreshCount = 0
        let controller = makeController(
            dictationRuntime: runtime,
            refreshPermissionStates: { refreshCount += 1 },
            isSessionActive: { sessionActive }
        )

        controller.toggleTranscriptionFromMenuBar()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertEqual(refreshCount, 0)
        XCTAssertEqual(runtime.toggleCalls.count, 1)
        XCTAssertEqual(runtime.startCalls.count, 0)
    }

    func testShortcutCapturesStartOptionsBeforeAsynchronousRuntimeCommand() async {
        let runtime = AppShellTestDictationRuntime()
        var snapshots = 0
        let controller = makeController(
            dictationRuntime: runtime,
            currentStartOptions: {
                snapshots += 1
                return Self.makeStartOptions()
            }
        )
        controller.startTranscriptionForShortcut()
        XCTAssertEqual(snapshots, 1)
        let started = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(started)
        XCTAssertEqual(snapshots, 1)
    }

    private func makeController(
        dictationRuntime: DictationRuntimeControlling = AppShellTestDictationRuntime(),
        currentStartOptions: @escaping () -> DictationStartOptions = makeStartOptions,
        refreshPermissionStates: @escaping () -> Void = {},
        appendAudit: @escaping (String) -> Void = { _ in },
        appendDiagnostic: @escaping (String) -> Void = { _ in },
        currentRecordingStatus: @escaping () -> String = { "idle" },
        currentSelectedLanguageRawValue: @escaping () -> String = { "de" },
        currentPerformanceProfileRawValue: @escaping () -> String = { "auto" },
        isSessionActive: @escaping () -> Bool = { false },
        holdToDictateEnabled: @escaping () -> Bool = { true }
    ) -> SessionEntryController {
        SessionEntryController(
            dictationRuntime: dictationRuntime,
            currentStartOptions: currentStartOptions,
            refreshPermissionStates: refreshPermissionStates,
            appendAudit: appendAudit,
            appendDiagnostic: appendDiagnostic,
            currentRecordingStatus: currentRecordingStatus,
            currentSelectedLanguageRawValue: currentSelectedLanguageRawValue,
            currentPerformanceProfileRawValue: currentPerformanceProfileRawValue,
            isSessionActive: isSessionActive,
            holdToDictateEnabled: holdToDictateEnabled
        )
    }

    private func eventually(
        timeoutNanoseconds: UInt64 = 1_000_000_000,
        pollNanoseconds: UInt64 = 20_000_000,
        condition: () -> Bool
    ) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }
        return condition()
    }

    private nonisolated static func makeStartOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .german,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "provider",
            selectedVoiceModelID: "model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: false,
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
}
#endif
