import AppKit
import Foundation

@MainActor
final class AppLifecycleCoordinator {
    private let workspaceNotificationCenter: NotificationCenter
    private let notificationCenter: NotificationCenter
    private let onRefresh: (AppLifecycleEvent) -> Void
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var didWakeObserver: NSObjectProtocol?

    init(
        workspaceNotificationCenter: NotificationCenter,
        notificationCenter: NotificationCenter,
        onRefresh: @escaping (AppLifecycleEvent) -> Void
    ) {
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.notificationCenter = notificationCenter
        self.onRefresh = onRefresh
    }

    func start() {
        guard didBecomeActiveObserver == nil else { return }
        didBecomeActiveObserver = notificationCenter.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onRefresh(.appActive) }
        }
        didWakeObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onRefresh(.systemWake) }
        }
    }

    func stop() {
        if let didBecomeActiveObserver {
            notificationCenter.removeObserver(didBecomeActiveObserver)
        }
        if let didWakeObserver {
            workspaceNotificationCenter.removeObserver(didWakeObserver)
        }
        didBecomeActiveObserver = nil
        didWakeObserver = nil
    }

    isolated deinit { stop() }
}
