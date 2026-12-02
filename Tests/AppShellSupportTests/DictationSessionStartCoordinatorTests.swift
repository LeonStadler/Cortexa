import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import SnippetCore
import XCTest
@testable import AppShellSupport

final class DictationSessionStartCoordinatorTests: XCTestCase {
    func testActiveSessionContextRejectsAttemptForAnotherSession() {
        let sessionID = UUID()
        let options = makeOptions(muteMusicWhileDictating: false)
        let attempt = makeAttempt(sessionID: sessionID, options: options, runtimeMode: .streaming)
        let context = ActiveDictationSessionContext(attempt: attempt)

        XCTAssertEqual(context.sessionID, sessionID)
        XCTAssertEqual(context.attempt.sessionID, attempt.sessionID)
        XCTAssertEqual(
            context.attempt.configurationSnapshot.modelID,
            attempt.configurationSnapshot.modelID)
        XCTAssertEqual(context.locale, options.language.locale)
        XCTAssertTrue(context.matches(sessionID: sessionID))
        XCTAssertFalse(context.matches(sessionID: UUID()))
    }

    func testStartRunsStagesInOrderAndOnlyMutesWhenConfigured() async throws {
        let sessionID = UUID()
        let options = makeOptions(muteMusicWhileDictating: true)
        let attempt = makeAttempt(sessionID: sessionID, options: options, runtimeMode: .streaming)
        let steps = LockedStartSteps()
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { receivedAttempt in
                    XCTAssertEqual(receivedAttempt.sessionID, sessionID)
                    XCTAssertEqual(receivedAttempt.options.selectedVoiceModelID, options.selectedVoiceModelID)
                    XCTAssertEqual(receivedAttempt.runtimeMode, .streaming)
                    steps.append("begin-job")
                },
                ensureStartTaskActive: { receivedID in
                    XCTAssertEqual(receivedID, sessionID)
                    steps.append("ensure-active")
                },
                prepareStreamingTranscription: { steps.append("prepare-asr") },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { receivedID in
                    XCTAssertEqual(receivedID, sessionID)
                    steps.append("start-capture")
                }))

        try await coordinator.start(attempt: attempt)

        XCTAssertEqual(steps.snapshot(), [
            "begin-job", "ensure-active", "prepare-asr", "ensure-active", "prepare-capture",
            "mute-playback", "start-capture", "ensure-active"
        ])
    }

    func testStartStopsImmediatelyWhenStreamingPreparationIsCancelled() async {
        let steps = LockedStartSteps()
        let attempt = makeAttempt(
            sessionID: UUID(),
            options: makeOptions(muteMusicWhileDictating: true),
            runtimeMode: .streaming)
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { _ in steps.append("begin-job") },
                ensureStartTaskActive: { _ in steps.append("ensure-active") },
                prepareStreamingTranscription: {
                    steps.append("prepare-asr")
                    throw CancellationError()
                },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { _ in steps.append("start-capture") }))

        do {
            try await coordinator.start(attempt: attempt)
            XCTFail("Cancellation during ASR preparation must stop subsequent start stages.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(steps.snapshot(), ["begin-job", "ensure-active", "prepare-asr"])
    }

    func testStartSkipsPlaybackMutationWhenMuteIsDisabled() async throws {
        let steps = LockedStartSteps()
        let attempt = makeAttempt(
            sessionID: UUID(),
            options: makeOptions(muteMusicWhileDictating: false),
            runtimeMode: .finalize)
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { _ in steps.append("begin-job") },
                ensureStartTaskActive: { _ in steps.append("ensure-active") },
                prepareStreamingTranscription: { steps.append("prepare-asr") },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { _ in steps.append("start-capture") }))

        try await coordinator.start(attempt: attempt)

        XCTAssertFalse(steps.snapshot().contains("mute-playback"))
    }

    func testStartTaskRunsAccessPreparationCaptureAndRecordingInOrder() async {
        let sessionID = UUID()
        let options = makeOptions(muteMusicWhileDictating: true)
        let attempt = makeAttempt(sessionID: sessionID, options: options, runtimeMode: .streaming)
        let steps = LockedStartSteps()
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { _ in steps.append("begin-job") },
                ensureStartTaskActive: { _ in steps.append("ensure-active") },
                prepareStreamingTranscription: { steps.append("prepare-asr") },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { _ in steps.append("start-capture") }))

        await coordinator.runStartTask(
            sessionID: sessionID,
            options: options,
            reprocessTask: nil,
            taskOperations: DictationSessionStartTaskOperations(
                sessionAcceptsStartTask: { receivedID in
                    XCTAssertEqual(receivedID, sessionID)
                    steps.append("session-active")
                    return true
                },
                waitForJournalFinish: { steps.append("wait-journal") },
                requestMicrophonePermission: {
                    steps.append("request-microphone")
                    return true
                },
                finishPermissionInteraction: { steps.append("permission-finished") },
                publishDebug: { message in
                    if message.hasPrefix("permissions.microphone") {
                        steps.append("debug-microphone")
                    } else if message.hasPrefix("dictation.start.ready") {
                        steps.append("debug-ready")
                    }
                },
                publishDiagnostic: { _ in },
                handleMicrophoneDenied: { _ in steps.append("microphone-denied") },
                requestAccessibilityPermission: { requiresDirectInsertion in
                    XCTAssertTrue(requiresDirectInsertion)
                    steps.append("request-accessibility")
                    return true
                },
                prepareSpeechSession: { _, receivedID, accessibilityGranted in
                    XCTAssertEqual(receivedID, sessionID)
                    XCTAssertTrue(accessibilityGranted)
                    steps.append("prepare-speech-session")
                    return attempt
                },
                prepareTextTarget: { receivedID, _, accessibilityGranted in
                    XCTAssertEqual(receivedID, sessionID)
                    XCTAssertTrue(accessibilityGranted)
                    steps.append("prepare-target")
                },
                prepareRuntimeSession: { receivedAttempt in
                    XCTAssertEqual(receivedAttempt.sessionID, sessionID)
                    steps.append("prepare-session-context")
                },
                markRecordingStarted: { receivedID in
                    XCTAssertEqual(receivedID, sessionID)
                    steps.append("recording-transition")
                    return true
                },
                publishRecordingStarted: { receivedAttempt in
                    XCTAssertEqual(receivedAttempt.sessionID, sessionID)
                    steps.append("publish-recording")
                },
                finishJournal: { _ in steps.append("finish-journal") },
                handleCancellation: { _ in steps.append("cancel") },
                abortStart: { _, _ in steps.append("abort") }))

        XCTAssertEqual(steps.snapshot(), [
            "session-active",
            "wait-journal",
            "session-active",
            "request-microphone",
            "session-active",
            "permission-finished",
            "debug-microphone",
            "request-accessibility",
            "permission-finished",
            "prepare-speech-session",
            "ensure-active",
            "prepare-target",
            "prepare-session-context",
            "ensure-active",
            "begin-job",
            "ensure-active",
            "prepare-asr",
            "ensure-active",
            "prepare-capture",
            "mute-playback",
            "start-capture",
            "ensure-active",
            "debug-ready",
            "recording-transition",
            "publish-recording"
        ])
    }

    private func makeOptions(muteMusicWhileDictating: Bool) -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .balanced,
            selectedVoiceProviderID: "provider",
            selectedVoiceModelID: "model",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: muteMusicWhileDictating,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration())
    }

    private func makeAttempt(
        sessionID: UUID,
        options: DictationStartOptions,
        runtimeMode: DictationMode
    ) -> EffectiveDictationAttempt {
        let model = VoiceModelDescriptor(
            id: "test-model",
            providerID: "test-provider",
            displayName: "Test model",
            languageCode: "en",
            languageScope: .english,
            supportsTranslationToEnglish: false,
            speedScore: 1,
            accuracyScore: 1,
            sizeLabel: "test",
            installState: .bundled,
            localFileName: "test-model.bin",
            runtimeID: "whisper.cpp")
        let resolution = SpeechModelRuntimeResolution(
            sessionID: sessionID,
            options: options,
            artifact: SpeechModelArtifactResolution(
                modelDescriptor: model,
                modelFileName: "test-model.bin",
                artifactURL: URL(fileURLWithPath: "/models/test-model.bin")),
            configurationPolicy: .whisperCLI,
            usesManagedRuntime: false,
            onPreparation: {})
        return EffectiveDictationAttemptFactory().make(
            runtimeMode: runtimeMode,
            speechConfiguration: SpeechEngineConfigurationResult(
                resolvedModel: resolution,
                asrConfiguration: ASRConfig(
                    languageHint: "en",
                    initialPrompt: nil,
                    translationMode: .original,
                    modelID: model.id,
                    latencyProfile: runtimeMode == .streaming ? .streaming : .quality,
                    threadCount: 4,
                    beamSize: 1,
                    chunkMilliseconds: 280),
                didPrepareEngine: true),
            modelRevision: nil,
            aiModel: nil)
    }
}

private final class LockedStartSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
