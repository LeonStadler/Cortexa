import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationSessionTerminationCoordinatorTests: XCTestCase {
    func testStopDecisionWaitsForCleanupAndJournalAfterStopping() async {
        let sessionID = UUID()
        let trace = TerminationOperationTrace()
        let coordinator = makeCoordinator(trace: trace)

        await coordinator.prepareForTermination(decision: .stopActiveSession(sessionID: sessionID))

        XCTAssertEqual(trace.values, [
            "stop:\(sessionID.uuidString)",
            "cleanup",
            "journal"
        ])
    }

    func testStartingSessionDecisionCancelsThenWaitsForStartTaskCleanupAndJournal() async {
        let sessionID = UUID()
        let trace = TerminationOperationTrace()
        let coordinator = makeCoordinator(trace: trace)
        let taskGate = TerminationStartTaskGate()

        await coordinator.registerStartTask(for: sessionID) {
            await taskGate.waitUntilReleased()
            trace.append("start-task-finished-cancelled:\(Task.isCancelled)")
        }
        await taskGate.waitUntilStarted()

        let terminationTask = Task {
            await coordinator.prepareForTermination(
                decision: .cancelStartingSession(sessionID: sessionID))
        }

        let cancellationCleanupStarted = await trace.waitFor("cancel-cleanup")
        XCTAssertTrue(cancellationCleanupStarted)
        XCTAssertFalse(trace.values.contains("cleanup"))
        await taskGate.release()
        await terminationTask.value
        XCTAssertEqual(trace.values.first, "cancel:\(sessionID.uuidString)")
        XCTAssertEqual(trace.values, [
            "cancel:\(sessionID.uuidString)",
            "cancel-cleanup",
            "start-task-finished-cancelled:true",
            "cleanup",
            "journal"
        ])
    }

    func testActiveSessionSaveDecisionCancelsThenWaitsForStartTaskCleanupAndJournal() async {
        let sessionID = UUID()
        let trace = TerminationOperationTrace()
        let coordinator = makeCoordinator(trace: trace)
        let taskGate = TerminationStartTaskGate()

        await coordinator.registerStartTask(for: sessionID) {
            await taskGate.waitUntilReleased()
            trace.append("start-task-finished-cancelled:\(Task.isCancelled)")
        }
        await taskGate.waitUntilStarted()

        let terminationTask = Task {
            await coordinator.prepareForTermination(
                decision: .cancelActiveSession(sessionID: sessionID))
        }

        let cancellationCleanupStarted = await trace.waitFor("cancel-cleanup")
        XCTAssertTrue(cancellationCleanupStarted)
        XCTAssertFalse(trace.values.contains("cleanup"))
        await taskGate.release()
        await terminationTask.value
        XCTAssertEqual(trace.values.first, "cancel:\(sessionID.uuidString)")
        XCTAssertEqual(trace.values, [
            "cancel:\(sessionID.uuidString)",
            "cancel-cleanup",
            "start-task-finished-cancelled:true",
            "cleanup",
            "journal"
        ])
    }

    func testWaitForCleanupDoesNotStopOrCancelSession() async {
        let trace = TerminationOperationTrace()
        let coordinator = makeCoordinator(trace: trace)

        await coordinator.prepareForTermination(decision: .waitForCleanup)

        XCTAssertEqual(trace.values, ["cleanup", "journal"])
    }

    private func makeCoordinator(trace: TerminationOperationTrace) -> DictationSessionLifecycleCoordinator {
        DictationSessionLifecycleCoordinator(
            operations: DictationSessionLifecycleOperations(
                cleanupIsActive: { false },
                waitForCleanup: { trace.append("cleanup") },
                stopActiveSession: { trace.append("stop:\($0.uuidString)") },
                startSession: { _ in },
                publishStatus: { _, _ in },
                publishDebug: { _ in },
                waitForJournalFinish: { trace.append("journal") },
                admitCancellation: { sessionID in
                    trace.append("cancel:\(sessionID.uuidString)")
                    return true
                },
                waitForDurableJobStart: { _ in false },
                sessionIsCurrent: { _ in true },
                invalidateLiveInsertion: {},
                waitForInsertion: {},
                cancelSpeech: { _ in },
                markInterrupted: { _ in },
                stopAudioAndDrain: {},
                waitForCaptureStartCompletion: { _ in },
                flushAudioJournal: {},
                cleanupSession: { _ in
                    trace.append("cancel-cleanup")
                    return false
                },
                finishJournal: { _ in },
                publishDiagnostic: { _ in }), commandState: DictationSessionOwner())
    }
}

private final class TerminationOperationTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func append(_ value: String) {
        lock.lock()
        entries.append(value)
        lock.unlock()
    }

    func waitFor(_ value: String) async -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if values.contains(value) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return values.contains(value)
    }
}

private actor TerminationStartTaskGate {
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
