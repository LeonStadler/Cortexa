import ASRCore
import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

final class JournalFinalTranscriptionServiceTests: XCTestCase {
    func testFinalTranscriptionDrainsLiveStreamAndUsesConfirmedJournalWAV() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("journal_final_transcription_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let journalURL = root.appendingPathComponent("recording.f32")
        let confirmedSamples: [Float] = [0.125, -0.25, 0.5]
        let journalData = confirmedSamples.reduce(into: Data()) { data, sample in
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        try journalData.write(to: journalURL)
        let temporaryWAVURL = root.appendingPathComponent("recording.wav")
        let engine = JournalFinalTranscriptionTestEngine()

        let transcript = try await JournalFinalTranscriptionService().transcribe(
            engine: engine,
            journalURL: journalURL,
            confirmedSampleCount: Int64(confirmedSamples.count),
            temporaryWAVURL: temporaryWAVURL,
            audioConfiguration: AudioProcessingConfiguration(),
            asrConfiguration: ASRConfig(
                languageHint: "de",
                modelID: "test-model",
                latencyProfile: .streaming))

        XCTAssertTrue(engine.didFinishStreaming)
        XCTAssertTrue(engine.didTranscribeFile)
        XCTAssertEqual(engine.transcribedURL, temporaryWAVURL)
        XCTAssertEqual(engine.transcribedConfiguration?.latencyProfile, .streaming)
        XCTAssertEqual(engine.transcribedConfiguration?.beamSize, 1)
        XCTAssertEqual(engine.transcribedConfiguration?.chunkMilliseconds, 280)
        XCTAssertEqual(transcript.text, "journal result")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: temporaryWAVURL.path)[.size] as? NSNumber, 56)
    }
}

private final class JournalFinalTranscriptionTestEngine: SpeechRecognitionEngine {
    var onFailure: ((Error) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onPartial: ((PartialTranscript) -> Void)?
    var onFinalSegment: ((FinalSegment) -> Void)?
    private(set) var didFinishStreaming = false
    private(set) var didTranscribeFile = false
    private(set) var transcribedURL: URL?
    private(set) var transcribedConfiguration: ASRConfig?

    func prepare(modelAt path: URL, config: ASRConfig) async throws {}
    func startStreaming() throws {}
    func startStreamingForFileTranscription() throws {}
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {}
    func finishStreamingForFileTranscription() async throws { didFinishStreaming = true }
    func stopStreaming() async throws -> FinalTranscript { FinalTranscript(text: "unused", segments: [], language: nil) }
    func resetStreaming() {}
    func cancelStreaming() {}
    func cancelStreamingAndWait() async { cancelStreaming() }
    func releaseResources() {}

    func transcribeFile(url: URL) async throws -> FinalTranscript {
        XCTAssertTrue(didFinishStreaming)
        didTranscribeFile = true
        transcribedURL = url
        return FinalTranscript(text: "journal result", segments: [], language: "de")
    }

    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        transcribedConfiguration = configuration
        return try await transcribeFile(url: url)
    }
}
