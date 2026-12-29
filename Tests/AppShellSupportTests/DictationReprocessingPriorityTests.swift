import AIProcessingCore
import AudioCore
import XCTest
@testable import AppShellSupport

@MainActor
final class DictationReprocessingPriorityTests: XCTestCase {
    func testBackgroundFailureIsReportedBeforeForegroundDictationContinues() async {
        let started = expectation(description: "Background processing started")
        let failureReported = expectation(description: "Background failure is diagnosed")
        let permissionRequested = expectation(description: "Foreground continues to microphone permission")
        let release = ReprocessingTestLatch()
        let runtime = DictationRuntime(reprocessingOperation: { _ in
            started.fulfill()
            await release.wait()
            throw ReprocessingTestFailure.transcriptionFailed
        }, microphonePermissionOperation: {
            permissionRequested.fulfill()
            return false
        })
        runtime.onDiagnostic = { message in
            if message.contains("Hintergrund-Wiederverarbeitung wurde vor dem Diktat nicht abgeschlossen") {
                failureReported.fulfill()
            }
        }
        let reprocessor = runtime.makeReprocessingController()
        let background = Task { try await reprocessor.reprocessDictation(jobID: UUID()) }
        await fulfillment(of: [started], timeout: 2)

        await runtime.start(options: makeStartOptions())
        await release.open()
        do {
            try await background.value
            XCTFail("Injected background processing failure should propagate to its caller.")
        } catch is ReprocessingTestFailure {
        } catch {
            XCTFail("Unexpected background error: \(error)")
        }
        await fulfillment(of: [failureReported, permissionRequested], timeout: 2)
    }

    func testDictationCancelsAndWaitsForReprocessingBeforeStarting() async {
        let started = expectation(description: "Background processing started")
        let cancelled = expectation(description: "Background processing cancelled")
        let permissionRequested = expectation(description: "Foreground proceeds after cleanup")
        let release = ReprocessingTestLatch()
        let permissionCalls = PermissionCallRecorder()
        let runtime = DictationRuntime(reprocessingOperation: { _ in
            started.fulfill()
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelled.fulfill()
                await release.wait()
                throw CancellationError()
            }
        }, microphonePermissionOperation: {
            await permissionCalls.record()
            permissionRequested.fulfill()
            return false
        })
        let reprocessor = runtime.makeReprocessingController()
        let background = Task { try await reprocessor.reprocessDictation(jobID: UUID()) }
        await fulfillment(of: [started], timeout: 2)

        await runtime.start(options: makeStartOptions())
        await fulfillment(of: [cancelled], timeout: 2)
        do {
            try await reprocessor.reprocessDictation(jobID: UUID())
            XCTFail("A second background job must not start while dictation is reserved.")
        } catch {
            // The foreground reservation and the still draining job both prevent this.
        }

        try? await Task.sleep(for: .milliseconds(100))
        let callsBeforeRelease = await permissionCalls.count()
        XCTAssertEqual(callsBeforeRelease, 0, "Foreground must wait for background cleanup.")
        background.cancel()
        await release.open()
        do {
            try await background.value
            XCTFail("The interrupted background operation must report cancellation.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await fulfillment(of: [permissionRequested], timeout: 2)
    }

    func testSaveAndQuitCancelsAndWaitsForPendingStartTask() async {
        let permissionRequested = expectation(description: "Microphone permission requested")
        let runtime = DictationRuntime(microphonePermissionOperation: {
            permissionRequested.fulfill()
            try? await Task.sleep(for: .seconds(30))
            return false
        })
        var diagnostics: [String] = []
        runtime.onDiagnostic = { diagnostics.append($0) }

        await runtime.start(options: makeStartOptions())
        await fulfillment(of: [permissionRequested], timeout: 2)
        await runtime.saveDictationAndPrepareForTermination()

        XCTAssertFalse(
            diagnostics.contains(DictationRuntimeError.microphonePermissionDenied.localizedDescription),
            "A cancelled permission request must not be reported as a denied permission."
        )
    }

    private func makeStartOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming, language: .german, translationOutput: .original,
            performance: .auto, selectedVoiceProviderID: "provider", selectedVoiceModelID: "model",
            liveRewriteScope: .currentSentence, snippetRules: [], finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false, simulateKeypresses: false,
            restoreClipboardAfterPaste: false, autoSendAfterPaste: false,
            muteMusicWhileDictating: false, asrInitialPrompt: nil, dictionaryTerms: [],
            liveContextText: nil, finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(), soundFeedback: SoundFeedbackConfiguration())
    }
}

private enum ReprocessingTestFailure: LocalizedError {
    case transcriptionFailed

    var errorDescription: String? {
        "Injected transcription failure."
    }
}

private actor PermissionCallRecorder {
    private var calls = 0

    func record() { calls += 1 }
    func count() -> Int { calls }
}

private actor ReprocessingTestLatch {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}
