import ASRCore
import FluidASRMac

enum SpeechRecognitionEngineFactory {
    static func make(for backend: ASRBackend) -> any SpeechRecognitionEngine {
        switch backend {
        case .fluidAudio:
            return FluidSpeechEngine()
        case .nemoSpeech:
            return NemoSpeechEngine()
        case .whisperCpp, .coreMLHybrid:
            return WhisperCppEngine()
        }
    }

    static func backend(for descriptor: VoiceModelDescriptor) throws -> ASRBackend {
        switch descriptor.runtime {
        case .fluidAudio:
            return .fluidAudio
        case .nemoSpeech:
            return .nemoSpeech
        case .whisperCpp:
            return .whisperCpp
        case .unsupported(let runtimeID):
            throw ASREngineError.backendUnavailable(
                "Das Speech-Runtime \(runtimeID) für Modell \(descriptor.id) wird nicht unterstützt.")
        case .unregistered:
            throw ASREngineError.backendUnavailable(
                "Für Speech-Modell \(descriptor.id) ist keine lokale Runtime registriert.")
        }
    }

    static func make(for descriptor: VoiceModelDescriptor) throws -> any SpeechRecognitionEngine {
        make(for: try backend(for: descriptor))
    }
}
