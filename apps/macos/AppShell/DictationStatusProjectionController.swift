import Combine
import Foundation

@MainActor
final class DictationStatusProjectionController: ObservableObject {
    @Published private(set) var recordingStatus: DictationRuntimeStatus = .idle
    @Published private(set) var lastTranscript = ""
    @Published private(set) var lastTranscriptJobID: UUID?
    @Published private(set) var isSessionActive = false

    func updateRecordingStatus(_ status: DictationRuntimeStatus) {
        recordingStatus = status
    }

    func updateLastTranscript(_ transcript: String) {
        if lastTranscript != transcript {
            lastTranscriptJobID = nil
        }
        lastTranscript = transcript
    }

    func updateFinalTranscript(_ transcript: String, jobID: UUID?) {
        lastTranscript = transcript
        lastTranscriptJobID = jobID
    }

    func clearTranscriptIfDeletedHistoryMatches(
        deletedJobIDs: Set<UUID>,
        remainingEntries: [TranscriptHistoryEntry]
    ) {
        guard !isSessionActive else { return }
        guard !deletedJobIDs.isEmpty || remainingEntries.isEmpty else { return }
        lastTranscript = remainingEntries.first?.text ?? ""
        lastTranscriptJobID = remainingEntries.first?.id
    }

    func updateSessionActivity(_ isActive: Bool) {
        if isActive && !isSessionActive {
            lastTranscriptJobID = nil
        }
        isSessionActive = isActive
    }
}
