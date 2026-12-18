import ASRCore
import Foundation

#if canImport(AVFoundation)
import AVFoundation

public enum AudioCaptureError: Error, LocalizedError {
    case engineUnavailable
    case alreadyRunning
    case conversionFailed(String)
    case permissionDenied
    case bufferUnavailable

    public var errorDescription: String? {
        switch self {
        case .engineUnavailable: "Audioaufnahme konnte nicht gestartet werden."
        case .alreadyRunning: "Audioaufnahme läuft bereits."
        case .conversionFailed(let reason): "Audiokonvertierung fehlgeschlagen: \(reason)"
        case .permissionDenied: "Mikrofonzugriff wurde verweigert."
        case .bufferUnavailable: "Audiopuffer konnte nicht bereitgestellt werden."
        }
    }
}

func copyCapturedAudio(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
    guard let copy = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength) else {
        throw AudioCaptureError.bufferUnavailable
    }
    copy.frameLength = input.frameLength
    let source = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
    let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    guard source.count == destination.count else { throw AudioCaptureError.bufferUnavailable }
    for index in source.indices {
        guard let sourceData = source[index].mData, let destinationData = destination[index].mData,
              destination[index].mDataByteSize >= source[index].mDataByteSize else {
            throw AudioCaptureError.bufferUnavailable
        }
        memcpy(destinationData, sourceData, Int(source[index].mDataByteSize))
    }
    return copy
}

func convertCapturedAudio(
    _ input: AVAudioPCMBuffer, inputFormat: AVAudioFormat,
    targetFormat: AVAudioFormat, converter: AVAudioConverter
) throws -> AVAudioPCMBuffer {
    let capacity = AVAudioFrameCount(
        (Double(input.frameLength) * targetFormat.sampleRate) / inputFormat.sampleRate) + 64
    guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
        throw AudioCaptureError.bufferUnavailable
    }
    var supplied = false
    var conversionError: NSError?
    let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
        guard !supplied else {
            inputStatus.pointee = .noDataNow
            return nil
        }
        supplied = true
        inputStatus.pointee = .haveData
        return input
    }
    guard status != .error, conversionError == nil else {
        throw AudioCaptureError.conversionFailed(conversionError?.localizedDescription ?? "unbekannter Fehler")
    }
    return output
}

func drainCapturedAudio(converter: AVAudioConverter) throws -> [Float] {
    var samples: [Float] = []
    for _ in 0..<16 {
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 1024) else {
            throw AudioCaptureError.bufferUnavailable
        }
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            inputStatus.pointee = .endOfStream
            return nil
        }
        guard status != .error, conversionError == nil else {
            throw AudioCaptureError.conversionFailed(conversionError?.localizedDescription ?? "unbekannter Fehler")
        }
        if output.frameLength > 0 {
            guard let channel = output.floatChannelData?.pointee else { throw AudioCaptureError.bufferUnavailable }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        }
        if status == .endOfStream { return samples }
        guard status == .haveData else {
            throw AudioCaptureError.conversionFailed("Der Abschluss konnte nicht bestätigt werden.")
        }
    }
    throw AudioCaptureError.conversionFailed("Zu viele Restdaten beim Abschluss.")
}

final class CaptureBufferGate: @unchecked Sendable {
    enum Reservation: Equatable { case accepted, overflow, closed }

    private let condition = NSCondition()
    private let maximumFrames: Int
    private var pendingFrames = 0
    private var pendingSubmissions = 0
    private var closed = false

    init(maximumFrames: Int) { self.maximumFrames = maximumFrames }

    func reserve(frames: Int) -> Reservation {
        condition.lock()
        defer { condition.unlock() }
        guard !closed else { return .closed }
        guard frames > 0, frames <= maximumFrames - pendingFrames else {
            closed = true
            return .overflow
        }
        pendingFrames += frames
        pendingSubmissions += 1
        return .accepted
    }

    func submissionFinished() {
        condition.lock()
        pendingSubmissions -= 1
        if pendingSubmissions == 0 { condition.broadcast() }
        condition.unlock()
    }

    func release(frames: Int) {
        condition.lock()
        pendingFrames -= frames
        condition.unlock()
    }

    func closeAndWaitForSubmissions() {
        condition.lock()
        closed = true
        while pendingSubmissions > 0 { condition.wait() }
        condition.unlock()
    }

    func close() {
        condition.lock()
        closed = true
        condition.unlock()
    }
}

// The tap transfers a private buffer copy and its immutable format to the serial conversion queue.
private struct CapturedAudioTransfer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let format: AVAudioFormat
}

/// Engine lifecycle is protected by stateLock; conversion resources are drained on queue before reset.
/// Callback properties have their own lock and are always invoked after releasing it.
public final class AVAudioCaptureService: AudioCapture, @unchecked Sendable {
    public var onChunk: ((AudioChunk) -> Void)? {
        get { callbackLock.withLock { chunkHandler } }
        set { callbackLock.withLock { chunkHandler = newValue } }
    }
    public var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)? {
        get { callbackLock.withLock { interruptionHandler } }
        set { callbackLock.withLock { interruptionHandler = newValue } }
    }

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "cortexa.audio.capture", qos: .userInitiated)
    private let callbackQueue: DispatchQueue
    private let stateLock = NSLock()
    private let callbackLock = NSLock()
    private var chunkHandler: ((AudioChunk) -> Void)?
    private var interruptionHandler: (@Sendable (AudioInterruptionEvent) -> Void)?
    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var bufferGate: CaptureBufferGate?
    private var isRunning = false
    private var captureGeneration = CaptureActivationGeneration()

    public init() {
        callbackQueue = DispatchQueue(label: "cortexa.audio.capture-events")
    }

    init(callbackQueue: DispatchQueue) {
        self.callbackQueue = callbackQueue
    }

    public func requestPermissions() async -> Bool {
        #if os(macOS)
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized { return true }
        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
        }
        #else
        return await withCheckedContinuation { continuation in
            if #available(iOS 17, tvOS 17, watchOS 10, macCatalyst 17, *) {
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
            }
        }
        #endif
    }

    public func start() throws {
        _ = try startCapture(permit: nil)
    }

    /// Cancellation during system start is latched. Cancellation after activation
    /// must be coordinated with the active session's stop path by the caller.
    public func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try performCaptureActivation(
            permit: permit,
            sessionID: sessionID,
            start: { try startCapture(permit: permit) },
            rollback: { try stopCapture(expectedGeneration: $0) })
    }

    private func startCapture(permit: AudioCaptureStartPermit?) throws -> CaptureActivationID {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRunning else { throw AudioCaptureError.alreadyRunning }
        if permit?.isCancelled == true { throw CancellationError() }

        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0,
              let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioCaptureError.engineUnavailable
        }

        let gate = CaptureBufferGate(maximumFrames: max(1024, Int(inputFormat.sampleRate * 2)))
        self.converter = converter
        self.outputFormat = outputFormat
        self.bufferGate = gate
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            let reservation = gate.reserve(frames: frames)
            guard reservation == .accepted else {
                if case .overflow = reservation {
                    self.deliverInterruption("Audioverarbeitung ist überlastet.")
                }
                return
            }
            defer { gate.submissionFinished() }
            let ownedBuffer: AVAudioPCMBuffer
            do {
                ownedBuffer = try copyCapturedAudio(buffer)
            } catch {
                gate.release(frames: frames)
                gate.close()
                self.deliverInterruption(error.localizedDescription)
                return
            }
            let transfer = CapturedAudioTransfer(buffer: ownedBuffer, format: inputFormat)
            self.queue.async { [weak self] in
                defer { gate.release(frames: frames) }
                guard let self else { return }
                do {
                    guard let converter = self.converter, let outputFormat = self.outputFormat else {
                        throw AudioCaptureError.engineUnavailable
                    }
                    let converted = try convertCapturedAudio(
                        transfer.buffer,
                        inputFormat: transfer.format,
                        targetFormat: outputFormat,
                        converter: converter)
                    try self.publish(converted)
                } catch {
                    gate.close()
                    self.deliverInterruption(error.localizedDescription)
                }
            }
        }

        engine.prepare()
        do {
            if permit?.isCancelled == true { throw CancellationError() }
            try engine.start()
            isRunning = true
            return captureGeneration.next()
        } catch {
            input.removeTap(onBus: 0)
            self.converter = nil
            self.outputFormat = nil
            self.bufferGate = nil
            throw error
        }
    }

    public func stop() throws {
        try stopCapture(expectedGeneration: nil)
    }

    private func stopCapture(expectedGeneration: CaptureActivationID?) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isRunning else { return }
        guard captureGeneration.acceptsStop(expected: expectedGeneration) else { return }

        let gate = bufferGate
        gate?.closeAndWaitForSubmissions()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        var drainError: Error?
        queue.sync {
            do {
                if let converter {
                    let samples = try drainCapturedAudio(converter: converter)
                    if !samples.isEmpty {
                        onChunk?(AudioChunk(
                            pcm16kMonoFloat: samples,
                            sampleRate: 16_000,
                            channelCount: 1,
                            frameCount: samples.count))
                    }
                }
            } catch {
                drainError = error
            }
            converter = nil
            outputFormat = nil
            bufferGate = nil
        }
        isRunning = false
        if let drainError { throw AudioCaptureTerminalStopError(underlying: drainError) }
    }

    private func publish(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        guard let samples = buffer.floatChannelData?.pointee else { throw AudioCaptureError.bufferUnavailable }
        let frameCount = Int(buffer.frameLength)
        let chunk = AudioChunk(
            pcm16kMonoFloat: Array(UnsafeBufferPointer(start: samples, count: frameCount)),
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: frameCount)
        onChunk?(chunk)
    }

    func deliverInterruption(_ reason: String) {
        guard let handler = onInterruption else { return }
        callbackQueue.async {
            handler(.began(reason: reason))
        }
    }

}

#else

public enum AudioCaptureError: Error, LocalizedError {
    case engineUnavailable
    case alreadyRunning
    case conversionFailed(String)
    case permissionDenied
    case bufferUnavailable

    public var errorDescription: String? { "Audioaufnahme ist auf dieser Plattform nicht verfügbar." }
}

public final class AVAudioCaptureService: AudioCapture {
    public var onChunk: ((AudioChunk) -> Void)?
    public var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    public init() {}
    public func requestPermissions() async -> Bool { false }
    public func start() throws { throw AudioCaptureError.engineUnavailable }
    public func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try performCaptureActivation(
            permit: permit,
            sessionID: sessionID,
            start: { throw AudioCaptureError.engineUnavailable },
            rollback: { _ in })
    }
    public func stop() throws {}
}

#endif
