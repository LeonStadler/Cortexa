import Foundation

@MainActor
func withSpeechModelRemovalLease(
    modelID: String,
    begin: (String) throws -> SpeechModelRemovalLease,
    end: (SpeechModelRemovalLease) -> Void,
    operation: () async throws -> Void
) async throws {
    let lease = try begin(modelID)
    defer { end(lease) }
    try await operation()
}
