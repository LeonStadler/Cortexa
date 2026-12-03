import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class DiagnosticsController: ObservableObject {
    @Published private(set) var diagnosticsText = "Initializing ASR runtime..."
    @Published private(set) var debugLogText = ""
    @Published private(set) var debugModeEnabled: Bool

    private let auditLogger: AuditLogging
    private let debugLogger: AuditLogging
    private let preferencesStore: MacAppPreferencesStore
    private let currentRecordingStatus: () -> String
    private let currentPermissionSummary: () -> String
    private let currentCapabilitySummary: () -> String
    private let currentUpdaterStatusText: () -> String
    private var diagnosticLines: [String] = []
    private var debugLines: [String] = []

    init(
        auditLogger: AuditLogging,
        debugLogger: AuditLogging,
        preferencesStore: MacAppPreferencesStore,
        initialDebugModeEnabled: Bool,
        currentRecordingStatus: @escaping () -> String,
        currentPermissionSummary: @escaping () -> String,
        currentCapabilitySummary: @escaping () -> String,
        currentUpdaterStatusText: @escaping () -> String
    ) {
        self.auditLogger = auditLogger
        self.debugLogger = debugLogger
        self.preferencesStore = preferencesStore
        self.debugModeEnabled = initialDebugModeEnabled
        self.currentRecordingStatus = currentRecordingStatus
        self.currentPermissionSummary = currentPermissionSummary
        self.currentCapabilitySummary = currentCapabilitySummary
        self.currentUpdaterStatusText = currentUpdaterStatusText
    }

    func setDebugModeEnabled(_ isEnabled: Bool) {
        guard debugModeEnabled != isEnabled else { return }
        preferencesStore.save(isEnabled, forKey: MacAppPreferencesStore.Keys.debugModeEnabled)
        debugModeEnabled = isEnabled
        if isEnabled {
            appendDebug("debug-mode.enabled")
        } else {
            appendAudit("debug-mode.disabled")
        }
    }

    func appendDiagnostic(_ line: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        diagnosticLines.append("[\(timestamp)] \(line)")
        if diagnosticLines.count > 200 {
            diagnosticLines = Array(diagnosticLines.suffix(200))
        }
        diagnosticsText = diagnosticLines.joined(separator: "\n")
        appendAudit("diag \(line)")
    }

    func appendDebug(_ line: String) {
        guard debugModeEnabled else { return }

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(timestamp)] \(line)"
        debugLines.append(entry)
        if debugLines.count > 400 {
            debugLines = Array(debugLines.suffix(400))
        }
        debugLogText = debugLines.joined(separator: "\n")
        debugLogger.append(line)
        appendAudit("debug \(line)")
    }

    func appendAudit(_ line: String) {
        auditLogger.append(line)
    }

    func exportDiagnosticsReport() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "cortexa-diagnostics.txt"
        Self.configureSavePanel(panel, titleKey: "filepanel.export.diagnostics.title")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let report = [
            "Cortexa Diagnostics",
            "Status: \(currentRecordingStatus())",
            "Permissions: \(currentPermissionSummary())",
            "Capability: \(currentCapabilitySummary())",
            "Updater: \(currentUpdaterStatusText())",
            "Technical logging: \(debugModeEnabled ? "enabled" : "disabled")",
            "",
            diagnosticsText,
            "",
            "Technical Diagnostic Log",
            debugLogText.isEmpty ? "No technical diagnostic events captured." : debugLogText,
        ].joined(separator: "\n")

        do {
            try report.write(to: url, atomically: true, encoding: .utf8)
            appendDiagnostic("Diagnose exportiert")
            appendAudit("diagnostics.export path=\(url.path)")
        } catch {
            appendDiagnostic("Diagnose-Export fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func exportAuditLog() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "wispr-audit.log"
        Self.configureSavePanel(panel, titleKey: "filepanel.export.audit.title")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try auditLogger.export(to: url)
            appendDiagnostic("Audit-Log exportiert")
            appendAudit("audit.export path=\(url.path)")
        } catch {
            appendDiagnostic("Audit-Export fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func diagnosticsAndDebugCombinedForClipboard() -> String {
        [
            "=== Diagnostics ===",
            diagnosticsText,
            "",
            "=== Technical log ===",
            debugLogText.isEmpty ? "(empty)" : debugLogText,
        ].joined(separator: "\n")
    }

    func exportDebugLog() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "wispr-diagnostic-log.txt"
        Self.configureSavePanel(panel, titleKey: "filepanel.export.debug_log.title")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try debugLogger.export(to: url)
            appendDiagnostic("Diagnoseprotokoll exportiert")
            appendAudit("diagnostic-log.export path=\(url.path)")
        } catch {
            appendDiagnostic(
                "Diagnoseprotokoll-Export fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private static func localizedFilePanelString(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    private static func configureSavePanel(_ panel: NSSavePanel, titleKey: String) {
        panel.title = localizedFilePanelString(titleKey)
        panel.prompt = localizedFilePanelString("filepanel.save.prompt")
    }
}
