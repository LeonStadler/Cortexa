import AIProcessingCore
import AudioCore
import Foundation
import SessionCore
import SnippetCore
import XCTest
@testable import AppShellSupport

final class DictationSessionLifecycleCommandTests: XCTestCase {
    func testQueuedToggleUsesSessionStateWhenActorAcceptsCommand() async {
        let probe = SessionLifecycleCommandProbe()
        let state = DictationSessionOwner()
        let coordinator = makeCoordinatorWithState(cancellationAdmission: true, probe: probe, commandState: state,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })
        let actorEntered = expectation(description: "first command occupies actor")
        let secondSubmitted = expectation(description: "second command submitted")
        let release = DispatchSemaphore(value: 0)
        probe.setRecordHook { event in
            if event == .debug("dictation.cancel.begin") {
                actorEntered.fulfill()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        let first = Task.detached { @Sendable in
            await coordinator.cancelCurrentSession(decision: .missingSessionID)
        }
        await fulfillment(of: [actorEntered], timeout: 2)
        let second = Task.detached { @Sendable in
            secondSubmitted.fulfill()
            await coordinator.toggle(options: Self.makeOptions())
        }
        await fulfillment(of: [secondSubmitted], timeout: 2)
        let sessionID = UUID()
        XCTAssertEqual(state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        release.signal()
        await first.value
        await second.value
        XCTAssertTrue(probe.events.contains(.cancelAdmitted(sessionID)))
        XCTAssertFalse(probe.events.contains(.startOperation))
    }

    func testQueuedQuitUsesSessionStateWhenActorAcceptsCommand() async {
        let probe = SessionLifecycleCommandProbe()
        let state = DictationSessionOwner()
        let coordinator = makeCoordinatorWithState(cancellationAdmission: true, probe: probe, commandState: state,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })
        let actorEntered = expectation(description: "first command occupies actor")
        let quitSubmitted = expectation(description: "quit command submitted")
        let release = DispatchSemaphore(value: 0)
        probe.setRecordHook { event in
            if event == .debug("dictation.cancel.begin") {
                actorEntered.fulfill()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        let first = Task.detached { @Sendable in
            await coordinator.cancelCurrentSession(decision: .missingSessionID)
        }
        await fulfillment(of: [actorEntered], timeout: 2)
        let quit = Task.detached { @Sendable in
            quitSubmitted.fulfill()
            await coordinator.saveBeforeTermination()
        }
        await fulfillment(of: [quitSubmitted], timeout: 2)
        let sessionID = UUID()
        XCTAssertEqual(state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        release.signal()
        await first.value
        await quit.value
        XCTAssertTrue(probe.events.contains(.cancelAdmitted(sessionID)))
    }

    func testToggleIgnoreHasNoEffects() async {
        let probe = SessionLifecycleCommandProbe()
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })

        await coordinator.toggle(decision: .ignore, options: Self.makeOptions())

        XCTAssertTrue(probe.events.isEmpty)
    }

    func testToggleStartAwaitsTheStartOperation() async {
        let probe = SessionLifecycleCommandProbe()
        let startEntered = expectation(description: "Start operation entered")
        let startRelease = AsyncStream<Void>.makeStream()
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { options in
                probe.record(.startOperation)
                XCTAssertEqual(options.mode, .streaming)
                startEntered.fulfill()
                for await _ in startRelease.stream { break }
            },
            stopActiveSession: { _ in probe.record(.stopOperation) })
        let toggleReturned = expectation(description: "Toggle returned after start")

        let command = Task.detached { @Sendable in
            await coordinator.toggle(decision: .start, options: Self.makeOptions())
            probe.record(.toggleReturned)
            toggleReturned.fulfill()
        }

        await fulfillment(of: [startEntered], timeout: 1)
        XCTAssertFalse(probe.events.contains(.toggleReturned))
        startRelease.continuation.yield(())
        await fulfillment(of: [toggleReturned], timeout: 1)
        await command.value

        XCTAssertEqual(probe.events, [.startOperation, .toggleReturned])
    }

    func testToggleStopLaunchesStopWithoutWaitingForIt() async {
        let sessionID = UUID()
        let probe = SessionLifecycleCommandProbe()
        let stopEntered = expectation(description: "Stop operation entered")
        let stopRelease = AsyncStream<Void>.makeStream()
        let stopFinished = expectation(description: "Stop operation finished")
        let commandReturned = expectation(description: "Toggle returned while stop is pending")
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { id in
                probe.record(.stopOperation)
                XCTAssertEqual(id, sessionID)
                stopEntered.fulfill()
                for await _ in stopRelease.stream { break }
                probe.record(.stopFinished)
                stopFinished.fulfill()
            })

        let command = Task.detached { @Sendable in
            await coordinator.toggle(decision: .stop(sessionID: sessionID), options: Self.makeOptions())
            probe.record(.toggleReturned)
            commandReturned.fulfill()
        }

        await fulfillment(of: [stopEntered, commandReturned], timeout: 1)
        XCTAssertFalse(probe.events.contains(.stopFinished))
        stopRelease.continuation.yield(())
        await fulfillment(of: [stopFinished], timeout: 1)
        await command.value

        XCTAssertEqual(probe.events.filter { $0 == .stopOperation }.count, 1)
        guard let toggleReturnedIndex = probe.events.firstIndex(of: .toggleReturned),
              let stopFinishedIndex = probe.events.firstIndex(of: .stopFinished) else {
            XCTFail("Expected toggle return and stop completion")
            return
        }
        XCTAssertLessThan(toggleReturnedIndex, stopFinishedIndex)
    }

    func testToggleCancelStartingPreservesStatusMessageAndGateOrdering() async {
        let sessionID = UUID()
        let probe = SessionLifecycleCommandProbe()
        let startTaskGate = LifecycleCommandStartTaskGate()
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })

        await coordinator.registerStartTask(for: sessionID) {
            await startTaskGate.waitUntilReleased()
            probe.record(.startTaskCancellationObserved(Task.isCancelled))
        }
        await startTaskGate.waitUntilStarted()

        await coordinator.toggle(
            decision: .cancelStart(sessionID: sessionID),
            options: Self.makeOptions())

        XCTAssertEqual(probe.events, [
            .cancelAdmitted(sessionID),
            .liveInsertionInvalidated,
            .insertionBarrier,
            .speechCancelled,
            .durableStartWait,
            .interruptedPersisted,
            .audioStopped,
            .journalFlushed,
            .sessionCleaned,
            .status(.idle, sessionID),
            .diagnostic("Start wurde abgebrochen.")
        ])

        await startTaskGate.release()
        await coordinator.waitForStartTask(for: sessionID)
        XCTAssertEqual(probe.events.last, .startTaskCancellationObserved(true))
    }

    func testCancelMissingSessionPublishesOnlyDebugEvent() async {
        let probe = SessionLifecycleCommandProbe()
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })

        await coordinator.cancelCurrentSession(decision: .missingSessionID)

        XCTAssertEqual(probe.events, [.debug("dictation.cancel.begin")])
    }

    func testCancelNotRunningPublishesExistingDiagnostic() async {
        let probe = SessionLifecycleCommandProbe()
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })

        await coordinator.cancelCurrentSession(decision: .notRunning)

        XCTAssertEqual(
            probe.events,
            [.diagnostic(DictationRuntimeError.notRunning.localizedDescription)])
    }

    func testCancelActiveSessionPreservesGateOrderingAndFeedback() async {
        let sessionID = UUID()
        let probe = SessionLifecycleCommandProbe()
        let coordinator = makeCoordinator(
            cancellationAdmission: true,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })

        await coordinator.cancelCurrentSession(decision: .cancel(sessionID: sessionID))

        XCTAssertEqual(probe.events, [
            .debug("dictation.cancel.begin"),
            .cancelAdmitted(sessionID),
            .liveInsertionInvalidated,
            .insertionBarrier,
            .speechCancelled,
            .durableStartWait,
            .interruptedPersisted,
            .audioStopped,
            .journalFlushed,
            .sessionCleaned,
            .status(.idle, sessionID),
            .diagnostic("Diktat wurde abgebrochen."),
            .debug("dictation.cancel.completed")
        ])
    }

    func testCancelRejectedByLifecycleGatePreservesDiagnostic() async {
        let sessionID = UUID()
        let probe = SessionLifecycleCommandProbe()
        let coordinator = makeCoordinator(
            cancellationAdmission: false,
            probe: probe,
            startSession: { _ in probe.record(.startOperation) },
            stopActiveSession: { _ in probe.record(.stopOperation) })

        await coordinator.cancelCurrentSession(decision: .cancel(sessionID: sessionID))

        XCTAssertEqual(probe.events, [
            .debug("dictation.cancel.begin"),
            .cancelAdmitted(sessionID),
            .diagnostic("Der Diktatabschluss läuft bereits.")
        ])
    }

    private func makeCoordinator(
        cancellationAdmission: Bool,
        probe: SessionLifecycleCommandProbe,
        startSession: @escaping @Sendable (DictationStartOptions) async -> Void,
        stopActiveSession: @escaping @Sendable (UUID) async -> Void
    ) -> DictationSessionLifecycleCoordinator {
        makeCoordinatorWithState(cancellationAdmission: cancellationAdmission, probe: probe,
            commandState: DictationSessionOwner(), startSession: startSession, stopActiveSession: stopActiveSession)
    }

    private func makeCoordinatorWithState(
        cancellationAdmission: Bool,
        probe: SessionLifecycleCommandProbe,
        commandState: DictationSessionOwner,
        startSession: @escaping @Sendable (DictationStartOptions) async -> Void,
        stopActiveSession: @escaping @Sendable (UUID) async -> Void
    ) -> DictationSessionLifecycleCoordinator {
        DictationSessionLifecycleCoordinator(
            operations: DictationSessionLifecycleOperations(
                cleanupIsActive: { false },
                waitForCleanup: {},
                stopActiveSession: stopActiveSession,
                startSession: startSession,
                publishStatus: { status, sessionID in probe.record(.status(status, sessionID)) },
                publishDebug: { value in probe.record(.debug(value)) },
                waitForJournalFinish: {},
                admitCancellation: { sessionID in
                    probe.record(.cancelAdmitted(sessionID))
                    return cancellationAdmission
                },
                waitForDurableJobStart: { _ in
                    probe.record(.durableStartWait)
                    return false
                },
                sessionIsCurrent: { _ in true },
                invalidateLiveInsertion: { probe.record(.liveInsertionInvalidated) },
                waitForInsertion: { probe.record(.insertionBarrier) },
                cancelSpeech: { _ in probe.record(.speechCancelled) },
                markInterrupted: { _ in probe.record(.interruptedPersisted) },
                stopAudioAndDrain: { probe.record(.audioStopped) },
                waitForCaptureStartCompletion: { _ in },
                flushAudioJournal: { probe.record(.journalFlushed) },
                cleanupSession: { _ in
                    probe.record(.sessionCleaned)
                    return false
                },
                finishJournal: { _ in probe.record(.journalFinished) },
                publishDiagnostic: { value in probe.record(.diagnostic(value)) }), commandState: commandState)
    }

    private static func makeOptions() -> DictationStartOptions {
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
            soundFeedback: SoundFeedbackConfiguration())
    }
}

private enum SessionLifecycleCommandEvent: Equatable, Sendable {
    case startOperation
    case stopOperation
    case stopFinished
    case toggleReturned
    case startTaskCancellationObserved(Bool)
    case cancelAdmitted(UUID)
    case liveInsertionInvalidated
    case insertionBarrier
    case speechCancelled
    case durableStartWait
    case interruptedPersisted
    case audioStopped
    case journalFlushed
    case sessionCleaned
    case journalFinished
    case status(DictationRuntimeStatus, UUID)
    case diagnostic(String)
    case debug(String)
}

private actor LifecycleCommandStartTaskGate {
    private var started = false
    private var released = false
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }

    func waitUntilReleased() async {
        started = true
        startContinuation?.resume()
        startContinuation = nil
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private final class SessionLifecycleCommandProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [SessionLifecycleCommandEvent] = []
    private var recordHook: (@Sendable (SessionLifecycleCommandEvent) -> Void)?
    private let eventStream = AsyncStream<SessionLifecycleCommandEvent>.makeStream()

    var events: [SessionLifecycleCommandEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storedEvents
    }

    var stream: AsyncStream<SessionLifecycleCommandEvent> { eventStream.stream }

    func setRecordHook(_ hook: @escaping @Sendable (SessionLifecycleCommandEvent) -> Void) {
        lock.lock()
        recordHook = hook
        lock.unlock()
    }

    func record(_ event: SessionLifecycleCommandEvent) {
        lock.lock()
        storedEvents.append(event)
        let hook = recordHook
        lock.unlock()
        hook?(event)
        eventStream.continuation.yield(event)
    }
}
