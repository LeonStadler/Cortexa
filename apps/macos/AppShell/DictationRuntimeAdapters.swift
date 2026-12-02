import ASRCore
import AudioCore

struct DictationRuntimeAdapters {
    let audioCapture: any AudioCapture
    let initialSpeechEngine: any SpeechRecognitionEngine
    let initialSpeechRuntime: VoiceModelRuntime
    let makeSpeechEngine: SpeechRecognitionRuntimeController.EngineFactory
    let speechModelArtifactLocator: SpeechModelArtifactLocator
    let requestAccessibilityPermission: @Sendable (Bool) -> Bool
    let copyTranscriptToClipboard: @Sendable (String) -> Void

    static func live() -> DictationRuntimeAdapters {
        DictationRuntimeAdapters(
            audioCapture: AVAudioCaptureService(),
            initialSpeechEngine: SpeechRecognitionEngineFactory.makeDefault(),
            initialSpeechRuntime: .whisperCpp,
            makeSpeechEngine: { try SpeechRecognitionEngineFactory.make(for: $0) },
            speechModelArtifactLocator: SpeechModelArtifactLocator(),
            requestAccessibilityPermission: { promptIfNeeded in
                RuntimePermissionService().requestAccessibilityPermission(promptIfNeeded: promptIfNeeded)
            },
            copyTranscriptToClipboard: {
                StreamingTextInsertionService().copyTranscriptToClipboard($0)
            })
    }
}
