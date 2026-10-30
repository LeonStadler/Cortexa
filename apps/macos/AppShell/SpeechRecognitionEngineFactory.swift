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

    static func backend(for descriptor: VoiceModelDescriptor) throws -> ASRBackend {
        switch descriptor.runtimeID {
        case "fluidAudio":
            return .fluidAudio
        case "nemo-speech":
            return .nemoSpeech
        case nil where descriptor.providerID == VoiceProviderID.whisperCpp.rawValue:
            return .whisperCpp
        case let runtimeID? where runtimeID == "whisper.cpp":
            return .whisperCpp
        case let runtimeID?:
            throw ASREngineError.backendUnavailable(
                "Das Speech-Runtime \(runtimeID) für Modell \(descriptor.id) wird nicht unterstützt.")
        case nil:
            throw ASREngineError.backendUnavailable(
                "Für Speech-Modell \(descriptor.id) ist keine lokale Runtime registriert.")
        }
    }

    static func make(for descriptor: VoiceModelDescriptor) throws -> SpeechRecognitionEngine {
        make(for: try backend(for: descriptor))
    }
}
