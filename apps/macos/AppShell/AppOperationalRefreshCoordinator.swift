import Foundation

enum AppLifecycleEvent: String {
    case appActive = "app-active"
    case systemWake = "system-wake"
}

@MainActor
struct AppOperationalRefreshCoordinator {
    let revalidateHotkeys: () -> Void
    let updateCapabilitySummary: () -> Void
    let refreshPermissionsAfterExternalEvent: (String) -> Bool
    let appendAudit: (String) -> Void

    func refresh(_ event: AppLifecycleEvent) {
        let permissionsChanged = refreshPermissionsAfterExternalEvent(event.rawValue)
        if event == .systemWake {
            // A permission change has already caused a forced registration.
            if !permissionsChanged { revalidateHotkeys() }
            updateCapabilitySummary()
        }
        appendAudit("lifecycle.refresh reason=\(event.rawValue)")
    }
}
