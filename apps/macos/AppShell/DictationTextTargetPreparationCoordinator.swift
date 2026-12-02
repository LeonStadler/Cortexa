import Foundation

/// Prepares a session's initial text target without owning session or delivery state.
struct DictationTextTargetPreparationCoordinator {
    private let operations: DictationTextTargetPreparationOperations

    init(operations: DictationTextTargetPreparationOperations) {
        self.operations = operations
    }

    func prepare(
        sessionID: UUID,
        options: DictationStartOptions,
        accessibilityGranted: Bool
    ) throws {
        let requiresDirectInsertion = options.mode == .streaming
            || options.finalResultDeliveryMode == .insert
            || options.simulateKeypresses

        guard accessibilityGranted else {
            guard operations.clearTarget(sessionID) else { throw CancellationError() }
            if requiresDirectInsertion {
                operations.publishDiagnostic(
                    "Bedienungshilfen fehlen. Das Diktat läuft im eingeschränkten Modus ohne direktes Einfügen.")
            }
            return
        }

        let target = operations.captureFocusedTarget() ?? operations.resolveAvailableTarget()
        guard operations.bindTarget(target, sessionID) else { throw CancellationError() }
        guard target == nil else { return }

        operations.publishDiagnostic(
            "Kein Textfeld aktiv. Das Diktat startet trotzdem und wartet auf ein fokussiertes Ziel.")
        operations.schedulePendingTargetRetry()
    }
}

struct DictationTextTargetPreparationOperations {
    let captureFocusedTarget: () -> LockedTextTarget?
    let resolveAvailableTarget: () -> LockedTextTarget?
    let bindTarget: (LockedTextTarget?, UUID) -> Bool
    let clearTarget: (UUID) -> Bool
    let publishDiagnostic: (String) -> Void
    let schedulePendingTargetRetry: () -> Void
}
