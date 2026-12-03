import Combine
import Foundation

@MainActor
final class DictationStatusProjectionController: ObservableObject {
    @Published private(set) var recordingStatus: DictationRuntimeStatus = .idle
    @Published private(set) var lastTranscript = ""
    @Published private(set) var isSessionActive = false

    func updateRecordingStatus(_ status: DictationRuntimeStatus) {
        recordingStatus = status
    }

    func updateLastTranscript(_ transcript: String) {
        lastTranscript = transcript
    }

    func updateSessionActivity(_ isActive: Bool) {
        isSessionActive = isActive
    }
}
