import ASRCore
import FluidASRMac

enum SpeechRecognitionEngineFactory {
    static func make(for backend: ASRBackend) -> SpeechRecognitionEngine {
        switch backend {
        case .fluidAudio:
            return FluidSpeechEngine()
        case .whisperCpp, .coreMLHybrid, .nemoSpeech:
            return WhisperCppEngine()
        }
    }
}
