import Foundation
import XCTest
@testable import AppShellSupport

final class DictationJobOperationAdmissionTests: XCTestCase {
    func testCleanupReservationRejectsBusyRuntimeAndConflictingOperations() {
        let jobID = UUID()
        var admission = DictationJobOperationAdmission()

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
        var admission = DictationJobOperationAdmission()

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
        var admission = DictationJobOperationAdmission()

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
}
