import Foundation
import SessionCore

/// Keeps the session's target binding and live delivery target in sync under the runtime lock.
struct DictationSessionTargetBindingCoordinator {
    private let sessionLock: NSLock
    private let sessionState: DictationSessionOwner
    private let liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator

    init(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator
    ) {
        self.sessionLock = sessionLock
        self.sessionState = sessionState
        self.liveTextDeliveryCoordinator = liveTextDeliveryCoordinator
    }

    func bind(_ target: LockedTextTarget?, sessionID: UUID) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        guard sessionState.snapshot().sessionID == sessionID else { return false }
        let sessionSnapshot = sessionState.snapshot()
        let bindingID = target == nil ? nil : (sessionSnapshot.targetBindingID ?? UUID())
        guard sessionState.setTargetAvailability(sessionID: sessionID, bindingID: bindingID) == .applied
        else { return false }
        liveTextDeliveryCoordinator.begin(target: target)
        return true
    }

    func bindFirstTarget(_ target: LockedTextTarget, sessionID: UUID) -> String? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let snapshot = sessionState.snapshot()
        guard snapshot.sessionID == sessionID, snapshot.state.isRunning,
              snapshot.targetBindingID == nil,
              !liveTextDeliveryCoordinator.state.sessionHadBoundTarget else { return nil }
        guard sessionState.setTargetAvailability(sessionID: sessionID, bindingID: UUID()) == .applied else {
            return nil
        }
        return liveTextDeliveryCoordinator.bindManualTarget(target)
    }

    func clear(sessionID: UUID) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        guard sessionState.snapshot().sessionID == sessionID else { return false }
        guard sessionState.setTargetAvailability(sessionID: sessionID, bindingID: nil) == .applied
        else { return false }
        liveTextDeliveryCoordinator.begin(target: nil)
        liveTextDeliveryCoordinator.setWaitingForTarget(false)
        return true
    }

    func updateAvailability(_ target: LockedTextTarget?) {
        sessionLock.lock()
        defer { sessionLock.unlock() }

        let session = sessionState.snapshot()
        guard let sessionID = session.sessionID else { return }
        let bindingID = target == nil ? nil : (session.targetBindingID ?? UUID())
        _ = sessionState.setTargetAvailability(sessionID: sessionID, bindingID: bindingID)
    }
}
