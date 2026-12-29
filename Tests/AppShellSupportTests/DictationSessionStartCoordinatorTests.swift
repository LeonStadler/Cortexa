import AIProcessingCore
import ASRCore
import AudioCore
import Foundation
import SessionCore
import SnippetCore
import XCTest
@testable import AppShellSupport

final class DictationSessionStartCoordinatorTests: XCTestCase {
    func testCallbackInvalidationIsAtomicWithStartAdmission() {
        let sessionState = DictationSessionOwner()
        let trace = LockedStartAdmissionTrace()
        let sessionLock = NSLock()
        let invalidationEntered = DispatchSemaphore(value: 0)
        let finishInvalidation = DispatchSemaphore(value: 0)
        let competitorAttempted = DispatchSemaphore(value: 0)
        let competitorAcquired = DispatchSemaphore(value: 0)
        let admissionFinished = DispatchSemaphore(value: 0)
        let captureGate = DictationCaptureStartGate()
        let coordinator = DictationSessionStartAdmissionCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            operations: DictationSessionStartAdmissionOperations(
                hasBlockingOperation: { false },
                reserveCaptureStart: { captureGate.begin(sessionID: $0) != nil },
                releaseCaptureStart: { sessionID in
                    if let token = captureGate.invalidate(sessionID: sessionID) { _ = captureGate.finishCleanup(token) }
                },
                beginAIProcessingSession: { trace.beginAISession($0) },
                endAIProcessingSession: { trace.endAISession($0) },
                applyStartRequested: { sessionState.requestStart(sessionID: $0, mode: $1) },
                invalidateASRCallbacks: { _ in
                    invalidationEntered.signal()
                    finishInvalidation.wait()
                },
                beginSessionStatus: { trace.beginStatusSession($0) },
                currentReprocessingTask: { nil }))
        let options = makeOptions(muteMusicWhileDictating: false)
        DispatchQueue.global().async {
            _ = coordinator.admit(options: options)
            admissionFinished.signal()
        }
        defer { finishInvalidation.signal() }
        XCTAssertEqual(invalidationEntered.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            competitorAttempted.signal()
            sessionLock.lock()
            competitorAcquired.signal()
            sessionLock.unlock()
        }
        XCTAssertEqual(competitorAttempted.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(competitorAcquired.wait(timeout: .now() + 0.05), .timedOut)
        finishInvalidation.signal()
        XCTAssertEqual(admissionFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(competitorAcquired.wait(timeout: .now() + 2), .success)
    }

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

    func testSessionOwnerKeepsContextBoundAcrossReplacementAndCleanup() {
        let store = DictationSessionOwner()
        let firstSessionID = UUID()
        let firstAttempt = makeAttempt(
            sessionID: firstSessionID,
            options: makeOptions(muteMusicWhileDictating: false),
            runtimeMode: .streaming)
        let firstContext = ActiveDictationSessionContext(attempt: firstAttempt)

        _ = store.handle(.startRequested(sessionID: firstSessionID, mode: .streamingInsert))
        store.install(firstContext)

        XCTAssertNil(store.context(for: UUID()))
        XCTAssertEqual(store.context(for: firstSessionID)?.sessionID, firstSessionID)
        XCTAssertEqual(store.activeAttempt?.sessionID, firstSessionID)

        let replacementSessionID = UUID()
        let replacementAttempt = makeAttempt(
            sessionID: replacementSessionID,
            options: makeOptions(muteMusicWhileDictating: true),
            runtimeMode: .finalize)
        XCTAssertTrue(store.reset(sessionID: firstSessionID))
        _ = store.handle(.startRequested(sessionID: replacementSessionID, mode: .finalizeInsert))
        XCTAssertNil(store.context(for: firstSessionID))
        XCTAssertNil(store.activeAttempt)
        store.install(ActiveDictationSessionContext(attempt: replacementAttempt))

        XCTAssertNil(store.context(for: firstSessionID))
        XCTAssertEqual(store.context(for: replacementSessionID)?.sessionID, replacementSessionID)
        XCTAssertEqual(store.activeAttempt?.sessionID, replacementSessionID)

        XCTAssertFalse(store.reset(sessionID: firstSessionID))
        XCTAssertEqual(store.context(for: replacementSessionID)?.sessionID, replacementSessionID)

        let contextReadBeforeCleanup = store.context(for: replacementSessionID)
        XCTAssertTrue(store.reset(sessionID: replacementSessionID))
        XCTAssertNil(store.snapshot().sessionID)
        XCTAssertEqual(contextReadBeforeCleanup?.sessionID, replacementSessionID)
        XCTAssertNil(store.context(for: replacementSessionID))
        XCTAssertNil(store.activeAttempt)
        XCTAssertFalse(store.reset(sessionID: replacementSessionID))
    }

    func testSessionOwnerResetClearsCurrentStateAndAttemptContext() {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        let attempt = makeAttempt(
            sessionID: sessionID,
            options: makeOptions(muteMusicWhileDictating: false),
            runtimeMode: .streaming)
        _ = owner.requestStart(sessionID: sessionID, mode: .streamingInsert)
        owner.install(ActiveDictationSessionContext(attempt: attempt))

        XCTAssertTrue(owner.reset(sessionID: sessionID))

        XCTAssertNil(owner.snapshot().sessionID)
        XCTAssertNil(owner.context(for: sessionID))
        XCTAssertNil(owner.activeAttempt)
    }

    func testSessionOwnerStaleResetPreservesNewerSessionAndAttemptContext() {
        let owner = DictationSessionOwner()
        let previousSessionID = UUID()
        let currentSessionID = UUID()
        _ = owner.requestStart(sessionID: previousSessionID, mode: .streamingInsert)
        XCTAssertTrue(owner.reset(sessionID: previousSessionID))
        _ = owner.requestStart(sessionID: currentSessionID, mode: .finalizeInsert)
        let currentAttempt = makeAttempt(
            sessionID: currentSessionID,
            options: makeOptions(muteMusicWhileDictating: true),
            runtimeMode: .finalize)
        owner.install(ActiveDictationSessionContext(attempt: currentAttempt))

        XCTAssertFalse(owner.reset(sessionID: previousSessionID))

        XCTAssertEqual(owner.snapshot().sessionID, currentSessionID)
        XCTAssertEqual(owner.context(for: currentSessionID)?.sessionID, currentSessionID)
        XCTAssertEqual(owner.activeAttempt?.sessionID, currentSessionID)
    }

    func testSessionOwnerResetRetainsAbortAdmissionUntilExplicitRelease() throws {
        let owner = DictationSessionOwner()
        let sessionID = UUID()
        _ = owner.requestStart(sessionID: sessionID, mode: .streamingInsert)
        let admission = try XCTUnwrap(
            owner.reserveAbort(sessionID: sessionID, condition: .currentSession))

        XCTAssertTrue(owner.reset(sessionID: sessionID))
        XCTAssertTrue(owner.hasAbortAdmission)
        XCTAssertTrue(owner.releaseAbortAdmission(admission))
        XCTAssertFalse(owner.hasAbortAdmission)
    }

    func testSessionOwnerStaleResetCannotRaceWithNewSessionContextInstall() {
        let store = DictationSessionOwner()
        let previousSessionID = UUID()
        let nextSessionID = UUID()
        _ = store.handle(.startRequested(sessionID: previousSessionID, mode: .streamingInsert))
        store.install(ActiveDictationSessionContext(attempt: makeAttempt(
            sessionID: previousSessionID,
            options: makeOptions(muteMusicWhileDictating: false),
            runtimeMode: .streaming)))
        let nextContext = LockedTestSessionContext(ActiveDictationSessionContext(attempt: makeAttempt(
            sessionID: nextSessionID,
            options: makeOptions(muteMusicWhileDictating: true),
            runtimeMode: .finalize)))
        XCTAssertTrue(store.reset(sessionID: previousSessionID))
        _ = store.handle(.startRequested(sessionID: nextSessionID, mode: .finalizeInsert))

        DispatchQueue.concurrentPerform(iterations: 2) { operationIndex in
            if operationIndex == 0 {
                nextContext.install(into: store)
            } else {
                _ = store.reset(sessionID: previousSessionID)
            }
        }

        XCTAssertEqual(store.context(for: nextSessionID)?.sessionID, nextSessionID)
        XCTAssertNil(store.context(for: previousSessionID))
        XCTAssertEqual(store.snapshot().sessionID, nextSessionID)
        XCTAssertEqual(store.activeAttempt?.sessionID, nextSessionID)
    }

    func testOwnerRejectsContextFromSessionThatWasNeverAdmitted() {
        let owner = DictationSessionOwner()
        let activeSessionID = UUID()
        let staleAttempt = makeAttempt(
            sessionID: UUID(),
            options: makeOptions(muteMusicWhileDictating: false),
            runtimeMode: .streaming)
        _ = owner.handle(.startRequested(sessionID: activeSessionID, mode: .streamingInsert))

        owner.install(ActiveDictationSessionContext(attempt: staleAttempt))

        XCTAssertNil(owner.context(for: staleAttempt.sessionID))
        XCTAssertNil(owner.activeAttempt)
        XCTAssertEqual(owner.snapshot().sessionID, activeSessionID)
    }

    func testStartAdmissionAcceptsOnlyOneConcurrentRequest() {
        let sessionState = DictationSessionOwner()
        let trace = LockedStartAdmissionTrace()
        let sessionLock = NSLock()
        let coordinator = makeStartAdmissionCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            trace: trace,
            hasBlockingOperation: { false },
            applyStartRequested: { sessionID, mode in
                sessionState.handle(.startRequested(sessionID: sessionID, mode: mode))
            })
        let results = LockedStartAdmissionResults()
        let options = makeOptions(muteMusicWhileDictating: false)

        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            results.append(coordinator.admit(options: options))
        }

        let admissions = results.snapshot().compactMap { result -> UUID? in
            guard case let .accepted(sessionID, _) = result else { return nil }
            return sessionID
        }
        XCTAssertEqual(admissions.count, 1)
        XCTAssertEqual(sessionState.snapshot().sessionID, admissions.first)
        XCTAssertTrue(sessionState.snapshot().state.isStarting)
        XCTAssertEqual(trace.beginCount, 1)
        XCTAssertEqual(trace.activeAISessionID, admissions.first)
        XCTAssertEqual(trace.invalidatedSessionIDs, admissions)
        XCTAssertEqual(trace.statusSessionIDs, admissions)
    }

    func testRejectedStartTransitionRollsBackAISessionWithoutPublishingStatus() {
        let sessionState = DictationSessionOwner()
        let trace = LockedStartAdmissionTrace()
        let sessionLock = NSLock()
        let coordinator = makeStartAdmissionCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            trace: trace,
            hasBlockingOperation: { false },
            applyStartRequested: { _, _ in .ignoredInvalidTransition })

        let result = coordinator.admit(options: makeOptions(muteMusicWhileDictating: false))

        guard case let .rejected(message) = result else {
            XCTFail("A rejected session transition must reject the start admission.")
            return
        }
        XCTAssertEqual(
            message,
            "Diktat kann aufgrund eines ungültigen Sitzungszustands nicht gestartet werden.")
        XCTAssertEqual(trace.beginCount, 1)
        XCTAssertEqual(trace.endedAISessionIDs, trace.begunAISessionIDs)
        XCTAssertNil(trace.activeAISessionID)
        XCTAssertTrue(trace.statusSessionIDs.isEmpty)
        XCTAssertTrue(trace.invalidatedSessionIDs.isEmpty)
        XCTAssertNil(sessionState.snapshot().sessionID)
    }

    func testCleanupReservationRejectsStartBeforeAnySessionSideEffects() {
        let sessionState = DictationSessionOwner()
        let trace = LockedStartAdmissionTrace()
        let sessionLock = NSLock()
        let jobOperations = DictationJobOperationCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            activeJobID: { nil },
            activeReprocessJobID: { nil },
            startReprocessing: { _ in nil })
        XCTAssertTrue(jobOperations.reserveAudioCleanup())
        let coordinator = makeStartAdmissionCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            trace: trace,
            hasBlockingOperation: {
                jobOperations.audioCleanupReservationIsActiveWhileSessionLocked
            },
            applyStartRequested: { sessionID, mode in
                sessionState.handle(.startRequested(sessionID: sessionID, mode: mode))
            })

        let blockedResult = coordinator.admit(options: makeOptions(muteMusicWhileDictating: false))

        guard case let .rejected(message) = blockedResult else {
            XCTFail("A session start must be rejected while orphan audio cleanup owns its reservation.")
            return
        }
        XCTAssertEqual(message, "Die lokale Wiederherstellung wird noch vorbereitet. Bitte kurz warten.")
        XCTAssertEqual(trace.beginCount, 0)
        XCTAssertTrue(trace.statusSessionIDs.isEmpty)
        XCTAssertNil(sessionState.snapshot().sessionID)

        jobOperations.releaseAudioCleanup()

        guard case .accepted = coordinator.admit(options: makeOptions(muteMusicWhileDictating: false)) else {
            XCTFail("A session start must be admitted after cleanup releases its reservation.")
            return
        }
        XCTAssertEqual(trace.beginCount, 1)
        XCTAssertEqual(trace.statusSessionIDs.count, 1)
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
                prepareStreamingTranscription: { _ in steps.append("prepare-asr") },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { receivedID in
                    XCTAssertEqual(receivedID, sessionID)
                    steps.append("start-capture")
                }))

        try await coordinator.start(attempt: attempt)

        XCTAssertEqual(steps.snapshot(), [
            "begin-job", "ensure-active", "prepare-asr", "ensure-active", "prepare-capture",
            "ensure-active", "mute-playback", "start-capture", "ensure-active"
        ])
    }

    func testCancellationDuringCapturePreparationDoesNotStartCaptureOrMute() async {
        let steps = LockedStartSteps()
        let attempt = makeAttempt(
            sessionID: UUID(), options: makeOptions(muteMusicWhileDictating: true), runtimeMode: .streaming)
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { _ in steps.append("begin-job") },
                ensureStartTaskActive: { _ in
                    if steps.snapshot().contains("prepare-capture") { throw CancellationError() }
                    steps.append("ensure-active")
                },
                prepareStreamingTranscription: { _ in steps.append("prepare-asr") },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { _ in steps.append("start-capture") }))

        do {
            try await coordinator.start(attempt: attempt)
            XCTFail("A cancelled start must not open the microphone.")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(steps.snapshot().contains("mute-playback"))
        XCTAssertFalse(steps.snapshot().contains("start-capture"))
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
                prepareStreamingTranscription: { _ in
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
                prepareStreamingTranscription: { _ in steps.append("prepare-asr") },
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
                prepareStreamingTranscription: { _ in steps.append("prepare-asr") },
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
                applyMicrophonePermissionDenied: { _ in false },
                publishMicrophonePermissionDeniedStatus: { _ in },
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
                finishCaptureStart: { _ in },
                sessionIsCurrent: { _ in true },
                stopAudioCapture: {},
                markInterrupted: { _ in },
                cleanupSession: { _ in true },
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
            "ensure-active",
            "mute-playback",
            "start-capture",
            "ensure-active",
            "debug-ready",
            "recording-transition",
            "publish-recording"
        ])
    }

    func testStartCancellationStopsAudioPersistsInterruptionCleansAndFinishesJournalInOrder() async {
        let steps = LockedStartSteps()

        await runStartTaskUntilCancellation(
            steps: steps,
            sessionIsCurrent: true,
            stopAudioCapture: { steps.append("stop-audio") },
            markInterrupted: { _ in steps.append("mark-interrupted") },
            cleanupSession: { _ in
                steps.append("cleanup")
                return true
            })

        XCTAssertEqual(steps.snapshot().suffix(6), [
            "prepare-speech",
            "check-current",
            "stop-audio",
            "mark-interrupted",
            "cleanup",
            "finish-journal"
        ])
    }

    func testStaleStartCancellationOnlyFinishesItsJournal() async {
        let steps = LockedStartSteps()

        await runStartTaskUntilCancellation(
            steps: steps,
            sessionIsCurrent: false,
            stopAudioCapture: { steps.append("stop-audio") },
            markInterrupted: { _ in steps.append("mark-interrupted") },
            cleanupSession: { _ in
                steps.append("cleanup")
                return true
            })

        XCTAssertEqual(steps.snapshot().suffix(3), [
            "prepare-speech",
            "check-current",
            "finish-journal"
        ])
    }

    func testStartCancellationContinuesCleanupAfterCaptureAndPersistenceErrors() async {
        let steps = LockedStartSteps()

        await runStartTaskUntilCancellation(
            steps: steps,
            sessionIsCurrent: true,
            stopAudioCapture: {
                steps.append("stop-audio")
                throw StartCancellationTestFailure.capture
            },
            markInterrupted: { _ in
                steps.append("mark-interrupted")
                throw StartCancellationTestFailure.persistence
            },
            cleanupSession: { _ in
                steps.append("cleanup")
                return false
            })

        XCTAssertEqual(steps.snapshot().suffix(8), [
            "prepare-speech",
            "check-current",
            "stop-audio",
            "diagnostic:Audioaufnahme konnte beim Abbruch nicht vollständig abgeschlossen werden: capture-error",
            "mark-interrupted",
            "diagnostic:Abbruchstatus konnte nicht gespeichert werden: persistence-error",
            "cleanup",
            "finish-journal"
        ])
    }

    func testDeniedMicrophoneTransitionsToErrorThenCleansUp() async {
        let steps = LockedStartSteps()

        await runStartTaskWithDeniedMicrophone(
            steps: steps,
            permissionTransitionAccepted: true)

        XCTAssertEqual(steps.snapshot(), [
            "wait-journal",
            "request-microphone",
            "finish-permission",
            "debug-microphone",
            "permission-transition",
            "error-status",
            "diagnostic",
            "cleanup"
        ])
    }

    func testDeniedMicrophoneSkipsEffectsWhenSessionTransitionIsRejected() async {
        let steps = LockedStartSteps()

        await runStartTaskWithDeniedMicrophone(
            steps: steps,
            permissionTransitionAccepted: false)

        XCTAssertEqual(steps.snapshot(), [
            "wait-journal",
            "request-microphone",
            "finish-permission",
            "debug-microphone",
            "permission-transition"
        ])
    }

    private func runStartTaskWithDeniedMicrophone(
        steps: LockedStartSteps,
        permissionTransitionAccepted: Bool
    ) async {
        let sessionID = UUID()
        let options = makeOptions(muteMusicWhileDictating: false)
        let attempt = makeAttempt(sessionID: sessionID, options: options, runtimeMode: .streaming)
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { _ in steps.append("begin-job") },
                ensureStartTaskActive: { _ in steps.append("ensure-active") },
                prepareStreamingTranscription: { _ in steps.append("prepare-asr") },
                prepareAudioCapture: { steps.append("prepare-capture") },
                mutePlayback: { steps.append("mute-playback") },
                startAudioCapture: { _ in steps.append("start-capture") }))

        await coordinator.runStartTask(
            sessionID: sessionID,
            options: options,
            reprocessTask: nil,
            taskOperations: DictationSessionStartTaskOperations(
                sessionAcceptsStartTask: { _ in true },
                waitForJournalFinish: { steps.append("wait-journal") },
                requestMicrophonePermission: {
                    steps.append("request-microphone")
                    return false
                },
                finishPermissionInteraction: { steps.append("finish-permission") },
                publishDebug: { message in
                    if message.hasPrefix("permissions.microphone") {
                        steps.append("debug-microphone")
                    }
                },
                publishDiagnostic: { _ in steps.append("diagnostic") },
                applyMicrophonePermissionDenied: { _ in
                    steps.append("permission-transition")
                    return permissionTransitionAccepted
                },
                publishMicrophonePermissionDeniedStatus: { _ in steps.append("error-status") },
                requestAccessibilityPermission: { _ in
                    steps.append("accessibility")
                    return true
                },
                prepareSpeechSession: { _, _, _ in
                    steps.append("prepare-speech")
                    return attempt
                },
                prepareTextTarget: { _, _, _ in steps.append("prepare-target") },
                prepareRuntimeSession: { _ in steps.append("prepare-session-context") },
                markRecordingStarted: { _ in
                    steps.append("recording-transition")
                    return true
                },
                publishRecordingStarted: { _ in steps.append("publish-recording") },
                finishJournal: { _ in steps.append("finish-journal") },
                finishCaptureStart: { _ in },
                sessionIsCurrent: { _ in true },
                stopAudioCapture: {},
                markInterrupted: { _ in },
                cleanupSession: { _ in
                    steps.append("cleanup")
                    return true
                },
                abortStart: { _, _ in steps.append("abort") }))
    }

    private func runStartTaskUntilCancellation(
        steps: LockedStartSteps,
        sessionIsCurrent: Bool,
        stopAudioCapture: @escaping () async throws -> Void,
        markInterrupted: @escaping (UUID) throws -> Void,
        cleanupSession: @escaping (UUID) async -> Bool
    ) async {
        let sessionID = UUID()
        let options = makeOptions(muteMusicWhileDictating: false)
        let coordinator = DictationSessionStartCoordinator(
            operations: DictationSessionStartOperations(
                beginDurableJob: { _ in },
                ensureStartTaskActive: { _ in },
                prepareStreamingTranscription: { _ in },
                prepareAudioCapture: {},
                mutePlayback: {},
                startAudioCapture: { _ in }))

        await coordinator.runStartTask(
            sessionID: sessionID,
            options: options,
            reprocessTask: nil,
            taskOperations: DictationSessionStartTaskOperations(
                sessionAcceptsStartTask: { _ in true },
                waitForJournalFinish: {},
                requestMicrophonePermission: { true },
                finishPermissionInteraction: {},
                publishDebug: { _ in },
                publishDiagnostic: { message in steps.append("diagnostic:\(message)") },
                applyMicrophonePermissionDenied: { _ in
                    XCTFail("Microphone must be available.")
                    return false
                },
                publishMicrophonePermissionDeniedStatus: { _ in
                    XCTFail("Microphone must be available.")
                },
                requestAccessibilityPermission: { _ in true },
                prepareSpeechSession: { _, _, _ in
                    steps.append("prepare-speech")
                    throw CancellationError()
                },
                prepareTextTarget: { _, _, _ in },
                prepareRuntimeSession: { _ in },
                markRecordingStarted: { _ in XCTFail("Cancelled preparation cannot record."); return false },
                publishRecordingStarted: { _ in XCTFail("Cancelled preparation cannot publish recording.") },
                finishJournal: { _ in steps.append("finish-journal") },
                finishCaptureStart: { _ in },
                sessionIsCurrent: { _ in
                    steps.append("check-current")
                    return sessionIsCurrent
                },
                stopAudioCapture: stopAudioCapture,
                markInterrupted: markInterrupted,
                cleanupSession: cleanupSession,
                abortStart: { _, _ in XCTFail("Cancellation must not use failure abort.") }))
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

    private func makeStartAdmissionCoordinator(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        trace: LockedStartAdmissionTrace,
        hasBlockingOperation: @escaping @Sendable () -> Bool,
        applyStartRequested: @escaping @Sendable (UUID, SessionMode) -> SessionEventDisposition
    ) -> DictationSessionStartAdmissionCoordinator {
        let captureGate = DictationCaptureStartGate()
        return DictationSessionStartAdmissionCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            operations: DictationSessionStartAdmissionOperations(
                hasBlockingOperation: hasBlockingOperation,
                reserveCaptureStart: { captureGate.begin(sessionID: $0) != nil },
                releaseCaptureStart: { sessionID in
                    if let token = captureGate.invalidate(sessionID: sessionID) { _ = captureGate.finishCleanup(token) }
                },
                beginAIProcessingSession: { trace.beginAISession($0) },
                endAIProcessingSession: { trace.endAISession($0) },
                applyStartRequested: applyStartRequested,
                invalidateASRCallbacks: { trace.invalidateCallbacks(for: $0) },
                beginSessionStatus: { trace.beginStatusSession($0) },
                currentReprocessingTask: { nil }))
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

private enum StartCancellationTestFailure: LocalizedError {
    case capture
    case persistence

    var errorDescription: String? {
        switch self {
        case .capture: "capture-error"
        case .persistence: "persistence-error"
        }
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

private final class LockedStartAdmissionResults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DictationSessionStartAdmission] = []

    func append(_ value: DictationSessionStartAdmission) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [DictationSessionStartAdmission] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private final class LockedStartAdmissionTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedBegunAISessionIDs: [UUID] = []
    private var storedEndedAISessionIDs: [UUID] = []
    private var storedStatusSessionIDs: [UUID] = []
    private var storedInvalidatedSessionIDs: [UUID] = []
    private var storedActiveAISessionID: UUID?

    var beginCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedBegunAISessionIDs.count
    }

    var begunAISessionIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return storedBegunAISessionIDs
    }

    var endedAISessionIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return storedEndedAISessionIDs
    }

    var statusSessionIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return storedStatusSessionIDs
    }

    var invalidatedSessionIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return storedInvalidatedSessionIDs
    }

    func invalidateCallbacks(for sessionID: UUID) {
        lock.lock()
        storedInvalidatedSessionIDs.append(sessionID)
        lock.unlock()
    }

    var activeAISessionID: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return storedActiveAISessionID
    }

    func beginAISession(_ sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard storedActiveAISessionID == nil else { return false }
        storedActiveAISessionID = sessionID
        storedBegunAISessionIDs.append(sessionID)
        return true
    }

    func endAISession(_ sessionID: UUID) {
        lock.lock()
        if storedActiveAISessionID == sessionID {
            storedActiveAISessionID = nil
        }
        storedEndedAISessionIDs.append(sessionID)
        lock.unlock()
    }

    func beginStatusSession(_ sessionID: UUID) {
        lock.lock()
        storedStatusSessionIDs.append(sessionID)
        lock.unlock()
    }
}

/// Keeps the mutable snippet matcher confined while the reset race is exercised.
private final class LockedTestSessionContext: @unchecked Sendable {
    private let lock = NSLock()
    private let context: ActiveDictationSessionContext

    init(_ context: ActiveDictationSessionContext) {
        self.context = context
    }

    func install(into owner: DictationSessionOwner) {
        lock.lock()
        defer { lock.unlock() }
        owner.install(context)
    }
}
