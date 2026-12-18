import Foundation

/// A speech recognizer that can process live audio and persisted recordings.
///
/// `prepare(modelAt:config:)` asynchronously loads and warms the selected model.
/// `cancelStreaming()` immediately invalidates the active session. When an adapter can have
/// inference still using resources after that call, `cancelStreamingAndWait()` must also drain it
/// before returning. `releaseResources()` drops model resources.
public protocol SpeechRecognitionEngine: AnyObject, Sendable {
    func prepare(modelAt path: URL, config: ASRConfig) async throws
    func startStreaming() throws
    /// Starts live recognition when the caller owns the complete final audio artifact.
    /// Implementations must not retain the full recording in memory. The session must be
    /// ended with `finishStreamingForFileTranscription()` before the caller transcribes its artifact.
    func startStreamingForFileTranscription() throws
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws
    /// Stops live capture and joins pending partial inference. The caller performs the final
    /// transcription from its confirmed audio artifact via `transcribeFile(url:)`.
    func finishStreamingForFileTranscription() async throws
    /// Returns runtime-specific options for the final file transcription of this session.
    func finalTranscriptionConfiguration(for configuration: ASRConfig) -> ASRConfig
    func stopStreaming() async throws -> FinalTranscript
    func resetStreaming()
    func cancelStreaming()
    /// Cancels active partial inference and waits until it can no longer consume runtime resources.
    func cancelStreamingAndWait() async
    func releaseResources()
    func transcribeFile(url: URL) async throws -> FinalTranscript
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript
    var onFailure: ((Error) -> Void)? { get set }
    var onDiagnostic: ((String) -> Void)? { get set }
    var onPartial: ((PartialTranscript) -> Void)? { get set }
    var onFinalSegment: ((FinalSegment) -> Void)? { get set }
}

public extension SpeechRecognitionEngine {
    func finalTranscriptionConfiguration(for configuration: ASRConfig) -> ASRConfig {
        configuration
    }
}

public protocol AudioCapture: AnyObject {
    func requestPermissions() async -> Bool
    func start() throws
    /// Validates and consumes the session permit before hardware activation.
    /// A cancellation observed during activation must stop that activation before
    /// returning; cancellation after activation remains the caller's stop responsibility.
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws
    func stop() throws
    var onChunk: ((AudioChunk) -> Void)? { get set }
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)? { get set }
}
