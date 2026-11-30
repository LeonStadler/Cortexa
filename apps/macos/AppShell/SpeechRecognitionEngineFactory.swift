import ASRCore
import FluidASRMac

enum SpeechRecognitionEngineFactory {
    static func makeDefault() -> any SpeechRecognitionEngine {
        WhisperCppEngine()
    }

    static func make(for runtime: VoiceModelRuntime) throws -> any SpeechRecognitionEngine {
        switch runtime {
        case .fluidAudio:
            return FluidSpeechEngine()
        case .nemoSpeech:
            return NemoSpeechEngine()
        case .whisperCpp:
            return makeDefault()
        case .unsupported(let runtimeID):
            throw ASREngineError.backendUnavailable(
                "Das Speech-Runtime \(runtimeID) wird nicht unterstützt.")
        case .unregistered:
            throw ASREngineError.backendUnavailable(
                "Für die ausgewählte Runtime ist kein lokaler Speech-Adapter registriert.")
        }
    }

    static func make(for descriptor: VoiceModelDescriptor) throws -> any SpeechRecognitionEngine {
        switch descriptor.runtime {
        case .unsupported(let runtimeID):
            throw ASREngineError.backendUnavailable(
                "Das Speech-Runtime \(runtimeID) für Modell \(descriptor.id) wird nicht unterstützt.")
        case .unregistered:
            throw ASREngineError.backendUnavailable(
                "Für Speech-Modell \(descriptor.id) ist keine lokale Runtime registriert.")
        case let runtime:
            return try make(for: runtime)
        }
    }
}
