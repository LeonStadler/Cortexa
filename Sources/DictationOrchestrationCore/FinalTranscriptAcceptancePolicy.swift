import AudioCore
import Foundation

/// Applies the audio-aware acceptance rule used before persisting or delivering a final ASR result.
public struct FinalTranscriptAcceptancePolicy: Sendable {
    private let suspiciousTokens: Set<String> = ["musik", "music", "you", "thanks"]
    private let placeholderTokens: Set<String> = [
        "blank audio",
        "blankaudio",
        "blank-audio",
        "no audio",
        "noaudio",
        "no speech",
        "nospeech",
        "silence",
        "stille",
    ]

    public init() {}

    public func shouldDiscard(_ text: String, speechActivity: SpeechActivitySnapshot) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return true }

        let lowered = normalized.lowercased()
        let normalizedToken = lowered.replacingOccurrences(
            of: "[^a-zA-ZäöüÄÖÜß]", with: "", options: .regularExpression)

        if placeholderTokens.contains(lowered) || placeholderTokens.contains(normalizedToken) {
            return true
        }

        if !speechActivity.isSpeechDetected
            || (
                speechActivity.maximumRMS < SpeechActivityDetector.rmsActivationThreshold
                    && speechActivity.maximumPeak < SpeechActivityDetector.peakActivationThreshold
            )
        {
            if normalized.count <= 24 {
                return true
            }
            if suspiciousTokens.contains(normalizedToken) {
                return true
            }
        }

        return false
    }
}
