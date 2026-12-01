import Foundation
import JobPersistence

final class DictationReprocessingController: DictationReprocessingControlling {
    typealias Admission = (UUID) -> Task<Void, Error>?

    private let coordinator: DictationReprocessingCoordinator
    private let admitOperation: Admission

    init(
        coordinator: DictationReprocessingCoordinator,
        admit: @escaping Admission
    ) {
        self.coordinator = coordinator
        self.admitOperation = admit
    }

    func reprocessDictation(jobID: UUID) async throws {
        guard let task = admitOperation(jobID) else {
            throw JobPersistenceError.invalidData("Ein anderes Diktat oder eine Wiederverarbeitung läuft bereits.")
        }
        try await coordinator.waitForCompletion(of: task)
    }
}
