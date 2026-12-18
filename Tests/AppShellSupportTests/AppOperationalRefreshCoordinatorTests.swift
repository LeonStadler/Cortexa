import AppKit
import XCTest
@testable import AppShellSupport

@MainActor
final class AppOperationalRefreshCoordinatorTests: XCTestCase {
    func testLifecycleObserversHandleActivationAndWakeOnceAndIgnoreOtherApps() {
        let workspace = NotificationCenter()
        let app = NotificationCenter()
        var events: [String] = []
        let operations = AppOperationalRefreshCoordinator(
            revalidateHotkeys: { events.append("hotkeys") },
            updateCapabilitySummary: { events.append("capabilities") },
            refreshPermissionsAfterExternalEvent: { events.append($0); return false },
            appendAudit: { _ in }
        )
        let lifecycle = AppLifecycleCoordinator(
            workspaceNotificationCenter: workspace,
            notificationCenter: app,
            onRefresh: operations.refresh
        )

        lifecycle.start()
        lifecycle.start()
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        XCTAssertTrue(events.isEmpty)
        app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(events, ["app-active"])
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        lifecycle.stop()
        app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(events, ["app-active", "system-wake", "hotkeys", "capabilities"])
    }

    func testWakeSkipsSecondRegistrationWhenPermissionsChanged() {
        let operations = AppOperationalRefreshCoordinator(
            revalidateHotkeys: { XCTFail("Hotkeys already registered") },
            updateCapabilitySummary: {},
            refreshPermissionsAfterExternalEvent: { _ in true },
            appendAudit: { _ in }
        )
        operations.refresh(.systemWake)
    }
}
