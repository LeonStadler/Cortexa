import Foundation
import JobPersistence

struct ReprocessingRequest: Sendable {
    enum Intent: Sendable {
        case resume
        case retranscribe(DictationStartOptions)
        case processText(DictationStartOptions)
    }

    let jobID: UUID
    let intent: Intent
}

final class DictationReprocessingController: DictationReprocessingControlling {
    typealias Admission = @Sendable (ReprocessingRequest) -> Task<Void, Error>?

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
        try await reprocessDictation(ReprocessingRequest(jobID: jobID, intent: .resume))
    }

    func reprocessDictation(_ request: ReprocessingRequest) async throws {
        guard let task = admitOperation(request) else {
            throw JobPersistenceError.invalidData("Ein anderes Diktat oder eine Wiederverarbeitung läuft bereits.")
        }
        try await coordinator.waitForCompletion(of: task)
    }
}
