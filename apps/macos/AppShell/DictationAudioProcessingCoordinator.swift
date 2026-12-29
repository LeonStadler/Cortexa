import AudioCore
import Foundation

/// Owns the mutable per-session audio analysis and preprocessing state.
final class DictationAudioProcessingCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var preprocessor = AudioPreprocessor()
    private var activityDetector = SpeechActivityDetector()

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        preprocessor.reset()
        activityDetector.reset()
    }

    func process(
        _ samples: [Float],
        configuration: AudioProcessingConfiguration
    ) -> AudioProcessingResult? {
        lock.lock()
        defer { lock.unlock() }
        activityDetector.observe(samples: samples)
        return preprocessor.process(samples, configuration: configuration)
    }

    func activitySnapshot() -> SpeechActivitySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return activityDetector.snapshot()
    }
}
