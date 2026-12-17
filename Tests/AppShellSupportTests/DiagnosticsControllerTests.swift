#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class DiagnosticsControllerTests: XCTestCase {
    func testSensitiveMarkedDiagnosticsDoNotReachVisibleTextOrExportedLogs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audit = AuditLogger(fileURL: root.appendingPathComponent("audit.log"))
        let debug = AuditLogger(fileURL: root.appendingPathComponent("debug.log"))
        let state = DiagnosticsControllerState(debugModeEnabled: true)
        let controller = DiagnosticsController(auditLogger: audit, debugLogger: debug,
            preferencesStore: MacAppPreferencesStore(userDefaults: state.userDefaults),
            initialDebugModeEnabled: true, currentRecordingStatus: { state.recordingStatus },
            currentPermissionSummary: { state.permissionSummary },
            currentCapabilitySummary: { state.capabilitySummary },
            currentUpdaterStatusText: { state.updaterStatusText })
        let values = ["prompt=private-test-phrase", "authorization: Bearer test-secret",
                      "context=private-context", "transcript=private-transcript"]
        for value in values {
            controller.appendDiagnostic(value)
            controller.appendDebug(value)
        }
        let auditExport = root.appendingPathComponent("audit-export.log")
        let debugExport = root.appendingPathComponent("debug-export.log")
        try await audit.export(to: auditExport)
        try await debug.export(to: debugExport)
        let visible = controller.diagnosticsAndDebugCombinedForClipboard()
        let exported = try String(contentsOf: auditExport, encoding: .utf8)
            + String(contentsOf: debugExport, encoding: .utf8)
        for fragment in ["private-test-phrase", "test-secret", "private-context", "private-transcript"] {
            XCTAssertFalse(visible.contains(fragment))
            XCTAssertFalse(exported.contains(fragment))
        }
        XCTAssertTrue(exported.contains("diagnostic.redacted"))
    }

    func testAppendDiagnosticUpdatesVisibleTextAndAuditLog() {
        let auditLogger = AppShellTestAuditLogger()
        let debugLogger = AppShellTestAuditLogger()
        let state = DiagnosticsControllerState()
        let controller = makeController(state: state, auditLogger: auditLogger, debugLogger: debugLogger)

        controller.appendDiagnostic("permission.changed")

        XCTAssertTrue(controller.diagnosticsText.contains("permission.changed"))
        XCTAssertEqual(auditLogger.appendedLines.last, "diag permission.changed")
    }

    func testDiagnosticsTextStartsWithRuntimeInitializationMessage() {
        let controller = makeController(
            state: DiagnosticsControllerState(),
            auditLogger: AppShellTestAuditLogger(),
            debugLogger: AppShellTestAuditLogger()
        )

        XCTAssertEqual(controller.diagnosticsText, "Initializing ASR runtime...")
        XCTAssertEqual(controller.debugLogText, "")
    }

    func testPublishedTextChangesWhenControllerAppendsDiagnostic() async {
        let controller = makeController(
            state: DiagnosticsControllerState(),
            auditLogger: AppShellTestAuditLogger(),
            debugLogger: AppShellTestAuditLogger()
        )
        let textUpdate = expectation(description: "diagnostic projection publishes its update")
        let observation = controller.$diagnosticsText
            .dropFirst()
            .sink { value in
                if value.contains("visible diagnostic") {
                    textUpdate.fulfill()
                }
            }

        controller.appendDiagnostic("visible diagnostic")

        await fulfillment(of: [textUpdate], timeout: 1)
        XCTAssertTrue(controller.diagnosticsText.contains("visible diagnostic"))
        withExtendedLifetime(observation) {}
    }

    func testDiagnosticAndDebugBuffersKeepTheirConfiguredLineLimits() {
        let state = DiagnosticsControllerState(debugModeEnabled: true)
        let controller = makeController(
            state: state,
            auditLogger: AppShellTestAuditLogger(),
            debugLogger: AppShellTestAuditLogger()
        )

        for index in 0..<205 {
            controller.appendDiagnostic("diagnostic-\(index)")
        }
        for index in 0..<405 {
            controller.appendDebug("debug-\(index)")
        }

        let diagnosticLines = controller.diagnosticsText.components(separatedBy: .newlines)
        let debugLines = controller.debugLogText.components(separatedBy: .newlines)
        XCTAssertEqual(diagnosticLines.count, 200)
        XCTAssertTrue(diagnosticLines.first?.contains("diagnostic-5") == true)
        XCTAssertTrue(diagnosticLines.last?.contains("diagnostic-204") == true)
        XCTAssertEqual(debugLines.count, 400)
        XCTAssertTrue(debugLines.first?.contains("debug-5") == true)
        XCTAssertTrue(debugLines.last?.contains("debug-404") == true)
    }

    func testAppendDebugOnlyWritesWhenDebugModeIsEnabled() {
        let auditLogger = AppShellTestAuditLogger()
        let debugLogger = AppShellTestAuditLogger()
        let state = DiagnosticsControllerState()
        let controller = makeController(state: state, auditLogger: auditLogger, debugLogger: debugLogger)

        controller.appendDebug("hidden")
        XCTAssertEqual(controller.debugLogText, "")
        XCTAssertTrue(debugLogger.appendedLines.isEmpty)

        controller.setDebugModeEnabled(true)
        controller.appendDebug("visible")

        XCTAssertTrue(controller.debugLogText.contains("visible"))
        XCTAssertEqual(debugLogger.appendedLines.last, "visible")
        XCTAssertEqual(auditLogger.appendedLines.last, "debug visible")
    }

    func testDebugModeSettingPersistsAndRecordsItsTransition() {
        let auditLogger = AppShellTestAuditLogger()
        let debugLogger = AppShellTestAuditLogger()
        let state = DiagnosticsControllerState()
        let controller = makeController(state: state, auditLogger: auditLogger, debugLogger: debugLogger)

        XCTAssertFalse(state.userDefaults.bool(forKey: MacAppPreferencesStore.Keys.debugModeEnabled))
        controller.setDebugModeEnabled(true)
        controller.setDebugModeEnabled(false)
        controller.setDebugModeEnabled(false)

        XCTAssertFalse(controller.debugModeEnabled)
        XCTAssertFalse(state.userDefaults.bool(forKey: MacAppPreferencesStore.Keys.debugModeEnabled))
        XCTAssertEqual(debugLogger.appendedLines, ["debug-mode.enabled"])
        XCTAssertEqual(auditLogger.appendedLines, ["debug debug-mode.enabled", "debug-mode.disabled"])
    }

    func testDiagnosticsAndDebugCombinedForClipboardUsesCurrentTextSnapshots() {
        let controller = makeController(
            state: DiagnosticsControllerState(
                debugModeEnabled: true
            ),
            auditLogger: AppShellTestAuditLogger(),
            debugLogger: AppShellTestAuditLogger()
        )
        controller.appendDiagnostic("diag body")
        controller.appendDebug("debug body")

        let combined = controller.diagnosticsAndDebugCombinedForClipboard()

        XCTAssertTrue(combined.contains("=== Diagnostics ==="))
        XCTAssertTrue(combined.contains("diag body"))
        XCTAssertTrue(combined.contains("=== Technical log ==="))
        XCTAssertTrue(combined.contains("debug body"))
    }

    private func makeController(
        state: DiagnosticsControllerState,
        auditLogger: AppShellTestAuditLogger,
        debugLogger: AppShellTestAuditLogger
    ) -> DiagnosticsController {
        DiagnosticsController(
            auditLogger: auditLogger,
            debugLogger: debugLogger,
            preferencesStore: MacAppPreferencesStore(userDefaults: state.userDefaults),
            initialDebugModeEnabled: state.debugModeEnabled,
            currentRecordingStatus: { state.recordingStatus },
            currentPermissionSummary: { state.permissionSummary },
            currentCapabilitySummary: { state.capabilitySummary },
            currentUpdaterStatusText: { state.updaterStatusText }
        )
    }
}

private final class DiagnosticsControllerState {
    var recordingStatus: String
    var permissionSummary: String
    var capabilitySummary: String
    var updaterStatusText: String
    let debugModeEnabled: Bool
    let userDefaults: UserDefaults
    init(
        recordingStatus: String = "Idle",
        permissionSummary: String = "Mic: granted",
        capabilitySummary: String = "Ready",
        updaterStatusText: String = "Idle",
        debugModeEnabled: Bool = false
    ) {
        self.recordingStatus = recordingStatus
        self.permissionSummary = permissionSummary
        self.capabilitySummary = capabilitySummary
        self.updaterStatusText = updaterStatusText
        self.debugModeEnabled = debugModeEnabled
        let suiteName = "DiagnosticsControllerTests.\(UUID().uuidString)"
        self.userDefaults = UserDefaults(suiteName: suiteName)!
        self.userDefaults.removePersistentDomain(forName: suiteName)
    }
}
#endif
