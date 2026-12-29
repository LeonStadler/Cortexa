#if canImport(XCTest)
import ASRCore
import Foundation
import XCTest

final class WhisperCppEngineSmokeTests: XCTestCase {
    func testInstalledWhisperEngineTranscribesConfiguredAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let cliPath = environment["CORTEXA_WHISPER_SMOKE_CLI"],
              let modelPath = environment["CORTEXA_WHISPER_SMOKE_MODEL"],
              let audioPath = environment["CORTEXA_WHISPER_SMOKE_AUDIO"] else {
            throw XCTSkip(
                "Set CORTEXA_WHISPER_SMOKE_CLI, CORTEXA_WHISPER_SMOKE_MODEL, and CORTEXA_WHISPER_SMOKE_AUDIO to run the installed Whisper adapter smoke.")
        }

        let modelURL = URL(fileURLWithPath: modelPath)
        let engine = WhisperCppEngine(cliPath: URL(fileURLWithPath: cliPath))
        defer { engine.releaseResources() }

        try await engine.prepare(
            modelAt: modelURL,
            config: ASRConfig(
                languageHint: "en",
                modelID: modelURL.lastPathComponent,
                maximumRecordingDurationSeconds: 60,
                latencyProfile: .quality))

        let transcript = try await engine.transcribeFile(url: URL(fileURLWithPath: audioPath))
        let normalizedTranscript = transcript.text.lowercased()

        XCTAssertFalse(transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertTrue(
            normalizedTranscript.contains("speech")
                && normalizedTranscript.contains("recognition"),
            "Whisper returned text, but the expected speech-recognition phrase was not recognized: \(transcript.text)")
    }
}
#endif
