import Foundation

struct FinalDictationEventOperations {
    let updateHistory: @MainActor (FinalTranscriptEvent) -> Void
    let handleDictionaryCandidates: @MainActor (FinalTranscriptEvent) -> Void
}

/// Keeps final-dictation app effects ordered without owning either feature's state.
@MainActor
struct FinalDictationEventCoordinator {
    private let operations: FinalDictationEventOperations

    init(operations: FinalDictationEventOperations) {
        self.operations = operations
    }

    func handle(_ event: FinalTranscriptEvent) {
        operations.updateHistory(event)
        operations.handleDictionaryCandidates(event)
    }
}
