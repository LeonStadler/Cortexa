import Foundation

/// Mutable delivery state read and changed only while DictationRuntime's session lock is held.
/// Keeping these values together prevents target, waiting, and preview snapshots from diverging.
struct LiveTextDeliverySnapshot {
    let target: LockedTextTarget?
    let isWaitingForTarget: Bool
    let latestPreview: String
}

struct LiveTextDeliveryState {
    private var target: LockedTextTarget?
    private var isWaitingForTarget = false
    private var latestPreview = ""

    func snapshot() -> LiveTextDeliverySnapshot {
        LiveTextDeliverySnapshot(
            target: target,
            isWaitingForTarget: isWaitingForTarget,
            latestPreview: latestPreview)
    }

    mutating func setTarget(_ target: LockedTextTarget?, waiting: Bool) {
        self.target = target
        isWaitingForTarget = waiting
    }

    mutating func setWaiting(_ waiting: Bool) {
        isWaitingForTarget = waiting
    }

    mutating func setLatestPreview(_ preview: String) {
        latestPreview = preview
    }

    mutating func reset() {
        target = nil
        isWaitingForTarget = false
        latestPreview = ""
    }
}
