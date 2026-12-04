import DictationOrchestrationCore
import Foundation

struct DictationLivePatchAdmissionSnapshot: Sendable {
    let generation: UInt64
    let transcriptVersion: LiveInsertionVersion?
    let isRunning: Bool
    let isStreaming: Bool
}

struct DictationLivePatchDeliveryOperations: Sendable {
    let currentAdmissionSnapshot: @Sendable () -> DictationLivePatchAdmissionSnapshot?
    let insertPatch: @Sendable (String) -> Void
}

/// Admits and serializes completed live-AI patches alongside ASR partial insertions.
struct DictationLivePatchDeliveryCoordinator: Sendable {
    private let insertionQueue: DictationTextInsertionQueue
    private let operations: DictationLivePatchDeliveryOperations

    init(
        insertionQueue: DictationTextInsertionQueue,
        operations: DictationLivePatchDeliveryOperations
    ) {
        self.insertionQueue = insertionQueue
        self.operations = operations
    }

    func deliver(_ result: LiveInsertionResult) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            insertionQueue.enqueue {
                defer { continuation.resume() }

                guard let snapshot = operations.currentAdmissionSnapshot(),
                      accepts(result, snapshot: snapshot),
                      !result.text.isEmpty else { return }
                operations.insertPatch(result.text)
            }
        }
    }

    private func accepts(
        _ result: LiveInsertionResult,
        snapshot: DictationLivePatchAdmissionSnapshot
    ) -> Bool {
        snapshot.generation == result.generation
            && snapshot.transcriptVersion?.accepts(result) == true
            && snapshot.isRunning
            && snapshot.isStreaming
    }
}
