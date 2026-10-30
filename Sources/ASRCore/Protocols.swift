import Foundation

/// A speech recognizer that can process live audio and persisted recordings.
///
/// `prepare(modelAt:config:)` asynchronously loads and warms the selected model.
/// Cancellation invalidates the active streaming session and prevents its results from
/// being published. An implementation may not be able to interrupt underlying native
/// or subprocess inference already in progress. `releaseResources()` drops model resources.
public protocol SpeechRecognitionEngine: AnyObject {
    func prepare(modelAt path: URL, config: ASRConfig) async throws
    func startStreaming() throws
    /// Starts live recognition when the caller owns the complete final audio artifact.
    /// The session must be ended with `finishStreamingForFileTranscription()`.
    func startStreamingForFileTranscription() throws
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws
    /// Stops live capture and joins pending partial inference. The caller performs the final
    /// transcription from its confirmed audio artifact via `transcribeFile(url:)`.
    func finishStreamingForFileTranscription() async throws
    func stopStreaming() async throws -> FinalTranscript
    func resetStreaming()
    func cancelStreaming()
    func releaseResources()
    func transcribeFile(url: URL) async throws -> FinalTranscript
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript
    var onFailure: ((Error) -> Void)? { get set }
    var onDiagnostic: ((String) -> Void)? { get set }
    var onPartial: ((PartialTranscript) -> Void)? { get set }
    var onFinalSegment: ((FinalSegment) -> Void)? { get set }
}

public extension SpeechRecognitionEngine {
    func startStreamingForFileTranscription() throws { try startStreaming() }
}

public protocol AudioCapture: AnyObject {
    func requestPermissions() async -> Bool
    func start() throws
    func stop() throws
    var onChunk: ((AudioChunk) -> Void)? { get set }
    var onInterruption: ((AudioInterruptionEvent) -> Void)? { get set }
}
