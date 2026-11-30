import Foundation

public struct SpeechActivitySnapshot: Equatable, Sendable {
    public let isSpeechDetected: Bool
    public let maximumRMS: Float
    public let maximumPeak: Float

    public init(isSpeechDetected: Bool, maximumRMS: Float, maximumPeak: Float) {
        self.isSpeechDetected = isSpeechDetected
        self.maximumRMS = maximumRMS
        self.maximumPeak = maximumPeak
    }
}

/// Tracks speech activity in normalized capture audio before optional preprocessing.
public struct SpeechActivityDetector: Sendable {
    public static let rmsActivationThreshold: Float = 0.008
    public static let rmsReleaseThreshold: Float = 0.004
    public static let peakActivationThreshold: Float = 0.028
    public static let peakReleaseThreshold: Float = 0.014
    public static let activationChunkCount = 2

    private var isSpeechDetected = false
    private var speechChunkStreak = 0
    private var maximumRMS: Float = 0
    private var maximumPeak: Float = 0

    public init() {}

    public mutating func reset() {
        isSpeechDetected = false
        speechChunkStreak = 0
        maximumRMS = 0
        maximumPeak = 0
    }

    public mutating func observe(samples: [Float]) {
        guard !samples.isEmpty else { return }

        var sumSquares: Float = 0
        var peak: Float = 0
        for sample in samples {
            sumSquares += sample * sample
            peak = max(peak, abs(sample))
        }

        let rms = sqrt(sumSquares / Float(samples.count))
        maximumRMS = max(maximumRMS, rms)
        maximumPeak = max(maximumPeak, peak)

        if rms >= Self.rmsActivationThreshold || peak >= Self.peakActivationThreshold {
            speechChunkStreak += 1
            if speechChunkStreak >= Self.activationChunkCount {
                isSpeechDetected = true
            }
        } else if rms < Self.rmsReleaseThreshold && peak < Self.peakReleaseThreshold {
            speechChunkStreak = max(0, speechChunkStreak - 1)
        }
    }

    public func snapshot() -> SpeechActivitySnapshot {
        SpeechActivitySnapshot(
            isSpeechDetected: isSpeechDetected,
            maximumRMS: maximumRMS,
            maximumPeak: maximumPeak)
    }
}
