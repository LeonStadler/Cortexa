import ApplicationServices
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationPendingTargetRetryCoordinatorTests: XCTestCase {
    func testRetryInsertsLatestPreviewOnceWhenTargetBecomesAvailable() async {
        let sessionID = UUID()
        let sessionState = makeStreamingSession(sessionID: sessionID)
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: nil)
        recordPendingPreview("older preview", in: delivery)
        recordPendingPreview("latest preview", in: delivery)
        let sessionProbe = RetrySessionProbe(sessionState: sessionState, delivery: delivery)
        let insertionQueue = DictationTextInsertionQueue(label: "dictation.pending-target-retry.available-test")
        let target = LockedRetryTarget()
        let trace = RetryInsertionTrace()
        let completedInsertion = expectation(description: "latest preview is inserted")
        let coordinator = makeCoordinator(
            insertionQueue: insertionQueue,
            delivery: delivery,
            sessionProbe: sessionProbe,
            target: target,
            trace: trace,
            insertionCompleted: completedInsertion)

        coordinator.scheduleIfNeeded()
        target.set(makeTarget())

        await fulfillment(of: [completedInsertion], timeout: 2)
        await waitForQueue(insertionQueue)
        coordinator.cancel()

        XCTAssertEqual(trace.insertedTexts, ["latest preview"])
        XCTAssertEqual(delivery.state.latestPreview, "latest preview")
        XCTAssertFalse(delivery.state.isWaitingForTarget)
    }

    func testSessionInvalidatedBeforeQueuedRetryCannotInsertPreview() async {
        let sessionID = UUID()
        let sessionState = makeStreamingSession(sessionID: sessionID)
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: nil)
        recordPendingPreview("stale preview", in: delivery)
        let sessionProbe = RetrySessionProbe(sessionState: sessionState, delivery: delivery)
        let insertionQueue = DictationTextInsertionQueue(label: "dictation.pending-target-retry.stale-test")
        let queueEntered = expectation(description: "insertion queue is held")
        let releaseQueue = DispatchSemaphore(value: 0)
        insertionQueue.enqueue {
            queueEntered.fulfill()
            _ = releaseQueue.wait(timeout: .now() + 5)
        }
        await fulfillment(of: [queueEntered], timeout: 2)

        let secondEligibilityCheck = expectation(description: "poll confirms its session before queueing")
        let queuedRetryEligibilityCheck = expectation(description: "queued retry revalidates the session")
        sessionProbe.onEligibilityCheck = { count in
            if count == 2 { secondEligibilityCheck.fulfill() }
            if count == 3 { queuedRetryEligibilityCheck.fulfill() }
        }
        let target = LockedRetryTarget()
        target.set(makeTarget())
        let trace = RetryInsertionTrace()
        let coordinator = makeCoordinator(
            insertionQueue: insertionQueue,
            delivery: delivery,
            sessionProbe: sessionProbe,
            target: target,
            trace: trace)

        coordinator.scheduleIfNeeded()
        await fulfillment(of: [secondEligibilityCheck], timeout: 2)
        sessionState.reset()
        delivery.reset()
        releaseQueue.signal()
        await fulfillment(of: [queuedRetryEligibilityCheck], timeout: 2)
        await waitForQueue(insertionQueue)
        coordinator.cancel()

        XCTAssertTrue(trace.insertedTexts.isEmpty)
    }

    func testCleanupCancellationAllowsNextStreamingSessionToRetry() async {
        let firstSessionID = UUID()
        let sessionState = makeStreamingSession(sessionID: firstSessionID)
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: nil)
        recordPendingPreview("old preview", in: delivery)
        let sessionProbe = RetrySessionProbe(sessionState: sessionState, delivery: delivery)
        let insertionQueue = DictationTextInsertionQueue(label: "dictation.pending-target-retry.next-session-test")
        let target = LockedRetryTarget()
        let trace = RetryInsertionTrace()
        let completedInsertion = expectation(description: "next session preview is inserted")
        let coordinator = makeCoordinator(
            insertionQueue: insertionQueue,
            delivery: delivery,
            sessionProbe: sessionProbe,
            target: target,
            trace: trace,
            insertionCompleted: completedInsertion)

        coordinator.scheduleIfNeeded()
        coordinator.cancel()
        sessionState.reset()
        delivery.reset()

        let nextSessionID = UUID()
        startStreamingSession(nextSessionID, in: sessionState)
        delivery.begin(target: nil)
        recordPendingPreview("new preview", in: delivery)
        target.set(makeTarget())
        coordinator.scheduleIfNeeded()

        await fulfillment(of: [completedInsertion], timeout: 2)
        await waitForQueue(insertionQueue)
        coordinator.cancel()

        XCTAssertEqual(trace.insertedTexts, ["new preview"])
        XCTAssertEqual(delivery.state.latestPreview, "new preview")
        XCTAssertFalse(delivery.state.isWaitingForTarget)
    }

    func testFinalizeSessionDoesNotScheduleStreamingTargetRetry() {
        let sessionID = UUID()
        let sessionState = SynchronizedSessionState()
        _ = sessionState.handle(.startRequested(sessionID: sessionID, mode: .finalizeInsert))
        _ = sessionState.handle(.recordingStarted(sessionID: sessionID))
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: nil)
        recordPendingPreview("not streaming", in: delivery)
        let sessionProbe = RetrySessionProbe(sessionState: sessionState, delivery: delivery)
        let insertionQueue = DictationTextInsertionQueue(label: "dictation.pending-target-retry.finalize-test")
        let target = LockedRetryTarget()
        target.set(makeTarget())
        let trace = RetryInsertionTrace()
        let coordinator = makeCoordinator(
            insertionQueue: insertionQueue,
            delivery: delivery,
            sessionProbe: sessionProbe,
            target: target,
            trace: trace)

        coordinator.scheduleIfNeeded()

        XCTAssertTrue(trace.insertedTexts.isEmpty)
        XCTAssertTrue(delivery.state.isWaitingForTarget)
        coordinator.cancel()
    }

    private func makeCoordinator(
        insertionQueue: DictationTextInsertionQueue,
        delivery: LiveTextDeliveryCoordinator,
        sessionProbe: RetrySessionProbe,
        target: LockedRetryTarget,
        trace: RetryInsertionTrace,
        insertionCompleted: XCTestExpectation? = nil
    ) -> DictationPendingTargetRetryCoordinator {
        DictationPendingTargetRetryCoordinator(
            insertionQueue: insertionQueue,
            liveTextDeliveryCoordinator: delivery,
            pollNanoseconds: 1_000_000,
            operations: DictationPendingTargetRetryOperations(
                currentWaitingStreamingSessionID: { sessionProbe.currentWaitingStreamingSessionID() },
                isWaitingStreamingSessionCurrent: { sessionProbe.isWaitingStreamingSessionCurrent($0) },
                makeLiveTextDeliveryOperations: {
                    LiveTextDeliveryOperations(
                        resolveAvailableTarget: { target.value },
                        insertText: { text, resolvedTarget, _, _ in
                            trace.recordInsertion(text)
                            return resolvedTarget
                        },
                        updateTargetAvailability: { _ in },
                        publishTranscript: { _ in },
                        scheduleRetry: {},
                        publishDiagnostic: { _ in insertionCompleted?.fulfill() },
                        abortSession: { _ in })
                }))
    }

    private func recordPendingPreview(_ text: String, in delivery: LiveTextDeliveryCoordinator) {
        delivery.insertLivePatch(
            text,
            maximumMutableCharacterCount: 72,
            operations: LiveTextDeliveryOperations(
                resolveAvailableTarget: { nil },
                insertText: { _, target, _, _ in target },
                updateTargetAvailability: { _ in },
                publishTranscript: { _ in },
                scheduleRetry: {},
                publishDiagnostic: { _ in },
                abortSession: { _ in }))
    }

    private func makeStreamingSession(sessionID: UUID) -> SynchronizedSessionState {
        let state = SynchronizedSessionState()
        startStreamingSession(sessionID, in: state)
        return state
    }

    private func startStreamingSession(_ sessionID: UUID, in state: SynchronizedSessionState) {
        _ = state.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert))
        _ = state.handle(.recordingStarted(sessionID: sessionID))
        _ = state.handle(.audioChunk(sessionID: sessionID))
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

    private func waitForQueue(_ queue: DictationTextInsertionQueue) async {
        await queue.waitUntilIdle()
    }
}

private final class RetrySessionProbe: @unchecked Sendable {
    private let sessionLock = NSLock()
    private let sessionState: SynchronizedSessionState
    private let delivery: LiveTextDeliveryCoordinator
    private let checkLock = NSLock()
    private var eligibilityCheckCount = 0
    var onEligibilityCheck: ((Int) -> Void)?

    init(sessionState: SynchronizedSessionState, delivery: LiveTextDeliveryCoordinator) {
        self.sessionState = sessionState
        self.delivery = delivery
    }

    func currentWaitingStreamingSessionID() -> UUID? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let session = sessionState.snapshot()
        guard session.state.isRunning,
              session.mode == .streamingInsert,
              delivery.state.isWaitingForTarget
        else { return nil }
        return session.sessionID
    }

    func isWaitingStreamingSessionCurrent(_ sessionID: UUID) -> Bool {
        let isCurrent = sessionLock.withLock {
            let session = sessionState.snapshot()
            return session.sessionID == sessionID
                && session.state.isRunning
                && session.mode == .streamingInsert
                && delivery.state.isWaitingForTarget
        }
        let checkNumber = checkLock.withLock {
            eligibilityCheckCount += 1
            return eligibilityCheckCount
        }
        onEligibilityCheck?(checkNumber)
        return isCurrent
    }
}

private final class LockedRetryTarget: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: LockedTextTarget?

    var value: LockedTextTarget? {
        lock.withLock { storedValue }
    }

    func set(_ target: LockedTextTarget?) {
        lock.withLock { storedValue = target }
    }
}

private final class RetryInsertionTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedInsertedTexts: [String] = []

    var insertedTexts: [String] {
        lock.withLock { storedInsertedTexts }
    }

    func recordInsertion(_ text: String) {
        lock.withLock { storedInsertedTexts.append(text) }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
