import Foundation

struct SpeechModelRemovalSessionActivity {
    let isActive: Bool
    let isStarting: Bool
}

struct SpeechModelRemovalReservationRequest {
    let modelID: String
    let token: UUID
    let sessionIsActive: Bool
    let sessionIsStarting: Bool
}

struct SpeechModelRemovalCoordinatorOperations {
    let sessionActivity: () -> SpeechModelRemovalSessionActivity
    let reserveRuntime: (SpeechModelRemovalReservationRequest) throws -> Void
    let releaseRuntime: (SpeechModelRemovalLease) throws -> Bool
    let endRuntime: (SpeechModelRemovalLease) -> Void
    let cancelRuntimeUnload: () -> Void
    let rebindCallbacksAfterRelease: () -> Void
}

/// Coordinates a model-removal lease without holding the session lock while releasing engine resources.
final class SpeechModelRemovalCoordinator: @unchecked Sendable {
    private let sessionLock: NSLock
    private let operations: SpeechModelRemovalCoordinatorOperations
    private var activeLeases: [String: UUID] = [:]

    init(sessionLock: NSLock, operations: SpeechModelRemovalCoordinatorOperations) {
        self.sessionLock = sessionLock
        self.operations = operations
    }

    func begin(modelID: String) throws -> SpeechModelRemovalLease {
        let lease = try withSessionLock { () throws -> SpeechModelRemovalLease in
            let activity = operations.sessionActivity()
            let token = UUID()
            try operations.reserveRuntime(SpeechModelRemovalReservationRequest(
                modelID: modelID,
                token: token,
                sessionIsActive: activity.isActive,
                sessionIsStarting: activity.isStarting))
            activeLeases[modelID] = token
            return SpeechModelRemovalLease(modelID: modelID, token: token)
        }

        operations.cancelRuntimeUnload()
        do {
            if try operations.releaseRuntime(lease) {
                operations.rebindCallbacksAfterRelease()
            }
            return lease
        } catch {
            end(lease)
            throw error
        }
    }

    func end(_ lease: SpeechModelRemovalLease) {
        withSessionLock {
            guard activeLeases[lease.modelID] == lease.token else { return }
            activeLeases.removeValue(forKey: lease.modelID)
            operations.endRuntime(lease)
        }
    }

    private func withSessionLock<T>(_ operation: () throws -> T) rethrows -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return try operation()
    }
}
