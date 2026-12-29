import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class DictationJobOperationAdmissionTests: XCTestCase {
    func testCleanupReservationRejectsBusyRuntimeAndConflictingOperations() {
        let jobID = UUID()
        let admission = DictationJobOperationAdmission()

        XCTAssertFalse(admission.beginAudioCleanup(canRun: false))
        XCTAssertTrue(admission.beginAudioCleanup(canRun: true))
        XCTAssertFalse(admission.beginAudioCleanup(canRun: true))
        XCTAssertFalse(admission.reserveDeletion(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil))
        XCTAssertFalse(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil,
            runtimeIsBusy: false))

        admission.finishAudioCleanup()

        XCTAssertTrue(admission.beginAudioCleanup(canRun: true))
    }

    func testDeletionReservationRejectsActiveReservedAndCleanupJobs() {
        let jobID = UUID()
        let admission = DictationJobOperationAdmission()

        XCTAssertFalse(admission.reserveDeletion(
            jobID: jobID,
            activeJobID: jobID,
            activeReprocessJobID: nil))
        XCTAssertFalse(admission.reserveDeletion(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: jobID))
        XCTAssertTrue(admission.reserveDeletion(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil))
        XCTAssertFalse(admission.reserveDeletion(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil))
        XCTAssertFalse(admission.beginAudioCleanup(canRun: true))
        XCTAssertFalse(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil,
            runtimeIsBusy: false))

        admission.releaseDeletion(jobID: jobID)

        XCTAssertTrue(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil,
            runtimeIsBusy: false))
    }

    func testReprocessingRejectsBusyRuntimeAndAnyActiveJob() {
        let jobID = UUID()
        let admission = DictationJobOperationAdmission()

        XCTAssertFalse(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: UUID(),
            activeReprocessJobID: nil,
            runtimeIsBusy: false))
        XCTAssertFalse(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: UUID(),
            runtimeIsBusy: false))
        XCTAssertFalse(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil,
            runtimeIsBusy: true))
        XCTAssertTrue(admission.canStartReprocessing(
            jobID: jobID,
            activeJobID: nil,
            activeReprocessJobID: nil,
            runtimeIsBusy: false))
    }

    func testRuntimeReleasesCleanupAndDeletionReservationsAfterStorageErrors() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("job-admission-release-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let infrastructure = DictationRuntimeFactory.makeInfrastructure(storageRootDirectory: root)
        let failingMaintenanceStore = FailingOnceDictationJobMaintenanceStore(
            base: infrastructure.maintenanceStore)
        let runtime = DictationRuntime(
            audioProcessingQueue: infrastructure.audioProcessingQueue,
            sessionJobStore: infrastructure.durableJobCoordinator,
            audioJournalStore: infrastructure.durableJobCoordinator,
            jobMaintenanceStore: failingMaintenanceStore,
            reprocessingJobStore: infrastructure.durableJobCoordinator,
            audioJournalArtifactAccess: infrastructure.audioJournalArtifactStore,
            finalizationJobAccess: infrastructure.durableJobCoordinator,
            reprocessingOperation: nil,
            microphonePermissionOperation: nil,
            adapters: .live())
        let jobs = makeJobPersistenceAdapter(for: runtime)

        XCTAssertThrowsError(try jobs.cleanupOrphanedAudioArtifacts())
        XCTAssertNoThrow(try jobs.cleanupOrphanedAudioArtifacts())

        let jobID = UUID()
        XCTAssertThrowsError(try jobs.deleteHistoryJob(id: jobID))
        XCTAssertNoThrow(try jobs.deleteHistoryJob(id: jobID))
    }

    func testRetentionFailureIsReportedThroughRuntimeDiagnostics() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("job-maintenance-retention-diagnostic-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let infrastructure = DictationRuntimeFactory.makeInfrastructure(storageRootDirectory: root)
        let failingMaintenanceStore = FailingOnceDictationJobMaintenanceStore(
            base: infrastructure.maintenanceStore)
        let runtime = DictationRuntime(
            audioProcessingQueue: infrastructure.audioProcessingQueue,
            sessionJobStore: infrastructure.durableJobCoordinator,
            audioJournalStore: infrastructure.durableJobCoordinator,
            jobMaintenanceStore: failingMaintenanceStore,
            reprocessingJobStore: infrastructure.durableJobCoordinator,
            audioJournalArtifactAccess: infrastructure.audioJournalArtifactStore,
            finalizationJobAccess: infrastructure.durableJobCoordinator,
            reprocessingOperation: nil,
            microphonePermissionOperation: nil,
            adapters: .live())
        let diagnosticPublished = expectation(description: "retention failure reaches runtime diagnostics")
        runtime.onDiagnostic = { message in
            if message.contains("injected retention failure") { diagnosticPublished.fulfill() }
        }

        let jobs = makeJobPersistenceAdapter(for: runtime)
        jobs.setAudioRetentionPolicy(.immediately)

        await fulfillment(of: [diagnosticPublished], timeout: 2)
    }
}

private final class FailingOnceDictationJobMaintenanceStore: DictationJobMaintenanceStoring, @unchecked Sendable {
    private let base: any DictationJobMaintenanceStoring
    private let lock = NSLock()
    private var shouldFailCleanup = true
    private var shouldFailDeletion = true
    private var shouldFailRetentionCleanup = true

    init(base: any DictationJobMaintenanceStoring) {
        self.base = base
    }

    func deleteHistoryJob(id: UUID) throws {
        let shouldFail = withLock {
            defer { shouldFailDeletion = false }
            return shouldFailDeletion
        }
        if shouldFail { throw JobPersistenceError.invalidData("injected deletion failure") }
        try base.deleteHistoryJob(id: id)
    }

    func cleanupOrphanedAudioArtifacts() throws -> Int {
        let shouldFail = withLock {
            defer { shouldFailCleanup = false }
            return shouldFailCleanup
        }
        if shouldFail { throw JobPersistenceError.invalidData("injected cleanup failure") }
        return try base.cleanupOrphanedAudioArtifacts()
    }

    func cleanupPendingJobDeletions() throws -> [UUID] { try base.cleanupPendingJobDeletions() }
    func markOrphanedJobsInterrupted() throws -> [UUID] { try base.markOrphanedJobsInterrupted() }
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] { try base.loadRecoverableDictations() }
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] { try base.loadCompletedHistoryEntries() }
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int {
        try base.importLegacyHistoryEntries(entries)
    }
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) { base.setAudioRetentionPolicy(policy) }
    func cleanupCompletedAudioJournals(policy: AudioRetentionPolicy, now: Date) throws {
        let shouldFail = withLock {
            defer { shouldFailRetentionCleanup = false }
            return shouldFailRetentionCleanup
        }
        if shouldFail { throw JobPersistenceError.invalidData("injected retention failure") }
        try base.cleanupCompletedAudioJournals(policy: policy, now: now)
    }
    func applyAudioRetention(jobID: UUID, onFailure: (Error) -> Void) {
        base.applyAudioRetention(jobID: jobID, onFailure: onFailure)
    }

    private func withLock<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}
