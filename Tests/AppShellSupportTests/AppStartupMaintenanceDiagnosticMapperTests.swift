import XCTest
@testable import AppShellSupport

final class AppStartupMaintenanceDiagnosticMapperTests: XCTestCase {
    func testMapsEveryStartupMaintenanceEventToItsExistingDiagnosticText() {
        XCTAssertEqual(
            AppStartupMaintenanceDiagnosticMapper.message(for: .pendingDeletionsCompleted(count: 2)),
            "2 ausstehende Diktatlöschungen wurden beim Start abgeschlossen.")
        XCTAssertEqual(
            AppStartupMaintenanceDiagnosticMapper.message(for: .pendingDeletionCleanupFailed("delete failed")),
            "delete failed")
        XCTAssertEqual(
            AppStartupMaintenanceDiagnosticMapper.message(for: .orphanedAudioRemoved(count: 3)),
            "3 verwaiste Audioartefakte wurden beim Start entfernt.")
        XCTAssertEqual(
            AppStartupMaintenanceDiagnosticMapper.message(for: .orphanedAudioCleanupFailed("remove failed")),
            "Verwaiste Audioartefakte konnten nicht bereinigt werden: remove failed")
        XCTAssertEqual(
            AppStartupMaintenanceDiagnosticMapper.message(for: .orphanedJobsInterrupted(count: 1)),
            "1 unterbrochene Diktate sind für eine manuelle Wiederaufnahme gesichert.")
        XCTAssertEqual(
            AppStartupMaintenanceDiagnosticMapper.message(for: .orphanedJobsCheckFailed("check failed")),
            "Unterbrochene Diktate konnten nicht geprüft werden: check failed")
    }
}
