import ASRCore
import Foundation

@MainActor
struct SpeechModelRemovalActionOperations {
    let begin: (String) throws -> SpeechModelRemovalLease
    let end: (SpeechModelRemovalLease) -> Void
    let remove: (VoiceModelDescriptor) async throws -> Void
    let appendDiagnostic: (String) -> Void
}

/// Coordinates the runtime lease and catalog mutation for a user-requested model removal.
@MainActor
final class SpeechModelRemovalActionCoordinator {
    private let operations: SpeechModelRemovalActionOperations

    init(operations: SpeechModelRemovalActionOperations) {
        self.operations = operations
    }

    func remove(_ descriptor: VoiceModelDescriptor) async {
        do {
            try await withSpeechModelRemovalLease(
                modelID: descriptor.id,
                begin: operations.begin,
                end: operations.end,
                operation: { try await self.operations.remove(descriptor) })
        } catch {
            operations.appendDiagnostic(
                "Speech-Modell kann derzeit nicht entfernt werden: \(error.localizedDescription)")
        }
    }
}
