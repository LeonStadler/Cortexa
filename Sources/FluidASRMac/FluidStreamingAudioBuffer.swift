#if os(macOS)
import ASRCore

struct FluidStreamingAudioBuffer {
    enum Retention { case fullRecording, externalFile }
    private let retention: Retention
    private let maximumBacklog = 16_000 * 60
    private(set) var samples: [Float] = []
    private(set) var baseOffset = 0
    private(set) var windowOffset = 0
    private var lastDecodedEnd = 0
    private var endOffset: Int { baseOffset + samples.count }

    init(retention: Retention) { self.retention = retention }

    mutating func append(_ input: UnsafeBufferPointer<Float>) throws {
        if retention == .externalFile, input.count > maximumBacklog - samples.count {
            throw ASREngineError.streamingBacklogExceeded(seconds: 60)
        }
        samples.append(contentsOf: input)
    }

    var shouldDecode: Bool {
        endOffset - windowOffset >= 16_000 && endOffset - lastDecodedEnd >= 8_000
    }

    mutating func nextWindow() -> (samples: [Float], offset: Int) {
        let start = windowOffset - baseOffset
        let end = min(samples.count, start + 240_000)
        lastDecodedEnd = retention == .externalFile ? baseOffset + end : endOffset
        return (Array(samples[start..<end]), windowOffset)
    }

    mutating func advance(to newOffset: Int) throws {
        guard newOffset > windowOffset, newOffset <= endOffset else {
            throw ASREngineError.invalidAudioBuffer
        }
        windowOffset = newOffset
        if retention == .externalFile {
            let consumed = newOffset - baseOffset
            samples = Array(samples.dropFirst(consumed))
            baseOffset = newOffset
        }
    }

    var requiresFileTranscription: Bool { retention == .externalFile }
}
#endif
