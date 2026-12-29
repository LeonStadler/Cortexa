import Foundation

struct DictationPendingTargetRetryOperations {
    let currentWaitingStreamingSessionID: () -> UUID?
    let isWaitingStreamingSessionCurrent: (UUID) -> Bool
    let makeLiveTextDeliveryOperations: () -> LiveTextDeliveryOperations?
}

/// Owns the polling-to-insertion bridge while streaming waits for a focused text target.
/// Session eligibility is supplied by the Runtime, which remains the authoritative state owner.
/// The poll worker is lock-protected, delivery state is internally synchronized, Runtime session
/// checks use its session lock, and all external delivery retries run on the serial insertion queue.
final class DictationPendingTargetRetryCoordinator: @unchecked Sendable {
    private let pendingInsertionCoordinator = PendingStreamingInsertionCoordinator()
    private let insertionQueue: DictationTextInsertionQueue
    private let liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator
    private let pollNanoseconds: UInt64
    private let operations: DictationPendingTargetRetryOperations

    init(
        insertionQueue: DictationTextInsertionQueue,
        liveTextDeliveryCoordinator: LiveTextDeliveryCoordinator,
        pollNanoseconds: UInt64,
        operations: DictationPendingTargetRetryOperations
    ) {
        self.insertionQueue = insertionQueue
        self.liveTextDeliveryCoordinator = liveTextDeliveryCoordinator
        self.pollNanoseconds = pollNanoseconds
        self.operations = operations
    }

    func scheduleIfNeeded() {
        guard let sessionID = operations.currentWaitingStreamingSessionID() else { return }
        pendingInsertionCoordinator.schedule(
            sessionID: sessionID,
            pollNanoseconds: pollNanoseconds,
            shouldContinue: { [weak self] expectedSessionID in
                self?.operations.isWaitingStreamingSessionCurrent(expectedSessionID) ?? false
            },
            retry: { [weak self] expectedSessionID in
                await self?.retryPendingInsertion(sessionID: expectedSessionID)
            })
    }

    func cancel() {
        pendingInsertionCoordinator.cancel()
    }

    private func retryPendingInsertion(sessionID: UUID) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            insertionQueue.enqueue { [weak self] in
                defer { continuation.resume() }
                guard let self,
                      self.operations.isWaitingStreamingSessionCurrent(sessionID)
                else { return }
                let pendingState = self.liveTextDeliveryCoordinator.state
                guard pendingState.isWaitingForTarget,
                      !pendingState.latestPreview.isEmpty,
                      let deliveryOperations = self.operations.makeLiveTextDeliveryOperations()
                else { return }
                self.liveTextDeliveryCoordinator.retryPendingInsertion(operations: deliveryOperations)
            }
        }
    }
}
