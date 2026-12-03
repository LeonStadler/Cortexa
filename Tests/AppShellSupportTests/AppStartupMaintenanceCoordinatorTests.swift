import Foundation
import XCTest
@testable import AppShellSupport

final class AppStartupMaintenanceCoordinatorTests: XCTestCase {
    func testMaintenanceOperationsRunOffMainThread() async {
        let coordinator = AppStartupMaintenanceCoordinator(
            operations: AppStartupMaintenanceOperations(
                cleanupPendingDeletions: {
                    XCTAssertFalse(Thread.isMainThread)
                    return []
                },
                cleanupOrphanedAudio: {
                    XCTAssertFalse(Thread.isMainThread)
                    return 0
                },
                setAudioRetentionPolicy: { _ in XCTAssertFalse(Thread.isMainThread) },
                markOrphanedJobsInterrupted: {
                    XCTAssertFalse(Thread.isMainThread)
                    return []
                }))

        let report = await coordinator.perform(audioRetentionPolicy: .sevenDays)

        XCTAssertTrue(report.events.isEmpty)
    }

    func testMaintenancePreservesOrderAndContinuesAfterIndependentFailure() async {
        let operations = StartupMaintenanceOperationRecorder()
        let coordinator = AppStartupMaintenanceCoordinator(
            operations: AppStartupMaintenanceOperations(
                cleanupPendingDeletions: {
                    operations.append("pending-deletions")
                    throw NSError(domain: "startup-test", code: 1)
                },
                cleanupOrphanedAudio: {
                    operations.append("orphaned-audio")
                    return 3
                },
                setAudioRetentionPolicy: { policy in
                    operations.append("retention-\(policy.rawValue)")
                },
                markOrphanedJobsInterrupted: {
                    operations.append("interrupted-jobs")
                    return [UUID(), UUID()]
                }
            )
        )

        let report = await coordinator.perform(audioRetentionPolicy: .sevenDays)

        XCTAssertEqual(
            operations.values,
            ["pending-deletions", "orphaned-audio", "retention-sevenDays", "interrupted-jobs"])
        XCTAssertEqual(report.events.count, 3)
        if case .pendingDeletionCleanupFailed(let message) = report.events[0] {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("The deletion failure should be reported before subsequent maintenance events.")
        }
        XCTAssertEqual(report.events[1], .orphanedAudioRemoved(count: 3))
        XCTAssertEqual(report.events[2], .orphanedJobsInterrupted(count: 2))
    }

    func testMaintenanceOmitsEventsWhenNoDataNeedsMaintenance() async {
        let operations = StartupMaintenanceOperationRecorder()
        let coordinator = AppStartupMaintenanceCoordinator(
            operations: AppStartupMaintenanceOperations(
                cleanupPendingDeletions: {
                    operations.append("pending-deletions")
                    return []
                },
                cleanupOrphanedAudio: {
                    operations.append("orphaned-audio")
                    return 0
                },
                setAudioRetentionPolicy: { _ in operations.append("retention") },
                markOrphanedJobsInterrupted: {
                    operations.append("interrupted-jobs")
                    return []
                }
            )
        )

        let report = await coordinator.perform(audioRetentionPolicy: .immediately)

        XCTAssertEqual(operations.values, ["pending-deletions", "orphaned-audio", "retention", "interrupted-jobs"])
        XCTAssertTrue(report.events.isEmpty)
    }

    func testEachMaintenanceFailureIsReportedWithoutStoppingLaterSteps() async {
        let operations = StartupMaintenanceOperationRecorder()
        let coordinator = AppStartupMaintenanceCoordinator(
            operations: AppStartupMaintenanceOperations(
                cleanupPendingDeletions: {
                    operations.append("pending-deletions")
                    throw NSError(domain: "startup-test", code: 1)
                },
                cleanupOrphanedAudio: {
                    operations.append("orphaned-audio")
                    throw NSError(domain: "startup-test", code: 2)
                },
                setAudioRetentionPolicy: { _ in operations.append("retention") },
                markOrphanedJobsInterrupted: {
                    operations.append("interrupted-jobs")
                    throw NSError(domain: "startup-test", code: 3)
                }
            )
        )

        let report = await coordinator.perform(audioRetentionPolicy: .thirtyDays)

        XCTAssertEqual(operations.values, ["pending-deletions", "orphaned-audio", "retention", "interrupted-jobs"])
        XCTAssertEqual(report.events.count, 3)
        if case .pendingDeletionCleanupFailed(let message) = report.events[0] {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Pending deletion failure should be reported first.")
        }
        if case .orphanedAudioCleanupFailed(let message) = report.events[1] {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Orphaned audio cleanup failure should be reported second.")
        }
        if case .orphanedJobsCheckFailed(let message) = report.events[2] {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("Orphaned job check failure should be reported last.")
        }
    }
}

private final class StartupMaintenanceOperationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValues: [String] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedValues
    }

    func append(_ value: String) {
        lock.lock()
        defer { lock.unlock() }
        storedValues.append(value)
    }
}
