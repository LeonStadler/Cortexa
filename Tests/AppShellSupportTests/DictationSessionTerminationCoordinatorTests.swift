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

        await coordinator.prepareForTermination(decision: .cancelStartingSession(sessionID: sessionID))

        XCTAssertEqual(trace.values, [
            "cancel:\(sessionID.uuidString)",
            "start-task:\(sessionID.uuidString)",
            "cleanup",
            "journal"
        ])
    }

    func testActiveSessionSaveDecisionCancelsThenWaitsForStartTaskCleanupAndJournal() async {
        let sessionID = UUID()
        let trace = TerminationOperationTrace()
        let coordinator = makeCoordinator(trace: trace)

        await coordinator.prepareForTermination(decision: .cancelActiveSession(sessionID: sessionID))

        XCTAssertEqual(trace.values, [
            "cancel:\(sessionID.uuidString)",
            "start-task:\(sessionID.uuidString)",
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

    private func makeCoordinator(trace: TerminationOperationTrace) -> DictationSessionTerminationCoordinator {
        DictationSessionTerminationCoordinator(
            operations: DictationSessionTerminationOperations(
                stopActiveSession: { trace.append("stop:\($0.uuidString)") },
                cancelSession: { trace.append("cancel:\($0.uuidString)") },
                waitForStartTask: { trace.append("start-task:\($0.uuidString)") },
                waitForCleanup: { trace.append("cleanup") },
                waitForJournalFinish: { trace.append("journal") }))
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
}
