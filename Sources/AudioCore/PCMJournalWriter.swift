import Foundation

public struct PCMJournalCheckpoint: Equatable, Sendable {
    public let sampleOffset: Int64
    public let byteOffset: Int64

    public init(sampleOffset: Int64) {
        self.sampleOffset = sampleOffset
        byteOffset = sampleOffset * Int64(MemoryLayout<Float>.size)
    }
}

public enum PCMJournalWriterError: Error, Equatable, LocalizedError, Sendable {
    case invalidConfiguration(String)
    case bufferOverflow(maximumPendingSamples: Int, requestedSamples: Int)
    case fileOperation(operation: String, message: String)
    case checkpointPersistenceFailed(String)
    case writerClosed

    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(reason):
            return "Invalid audio journal configuration: \(reason)"
        case let .bufferOverflow(limit, requested):
            return "Audio journal queue limit of \(limit) samples exceeded by a \(requested)-sample chunk."
        case let .fileOperation(operation, message):
            return "Audio journal \(operation) failed: \(message)"
        case let .checkpointPersistenceFailed(message):
            return "Audio journal checkpoint could not be persisted: \(message)"
        case .writerClosed:
            return "Audio journal writer is closed."
        }
    }
}

enum PCMJournalSyncPoint: Equatable, Sendable {
    case afterWrite
    case finish
}

struct PCMJournalWriterFileOperationHooks: @unchecked Sendable {
    let write: @Sendable (FileHandle, Data) throws -> Void
    let synchronize: @Sendable (FileHandle, PCMJournalSyncPoint) throws -> Void
    let close: @Sendable (FileHandle) throws -> Void

    static let system = PCMJournalWriterFileOperationHooks(
        write: { fileHandle, data in try fileHandle.write(contentsOf: data) },
        synchronize: { fileHandle, _ in try fileHandle.synchronize() },
        close: { fileHandle in try fileHandle.close() })
}

/// Journals normalized 16 kHz mono Float32 samples as little-endian bytes.
///
/// `enqueue` performs a bounded copy and schedules all file I/O elsewhere. It is not a
/// hard-realtime API: callers must stop capture when it throws `bufferOverflow`.
/// Each successful checkpoint follows a file sync and the supplied metadata callback;
/// a process crash can still lose audio that has not reached its callback. The writer
/// does not make filesystem data and repository metadata one atomic transaction.
public final class PCMJournalWriter: @unchecked Sendable {
    public typealias CheckpointHandler = @Sendable (PCMJournalCheckpoint) throws -> Void
    public typealias FailureHandler = @Sendable (PCMJournalWriterError) -> Void

    private let state: State
    private let fileHandle: FileHandle
    private let fileOperationHooks: PCMJournalWriterFileOperationHooks
    private let writerQueue: DispatchQueue
    private let checkpointHandler: CheckpointHandler
    private let failureHandler: FailureHandler
    private let schedulingLock = NSLock()
    private var finishRequested = false
    private var finishResult: Result<Void, Error>?
    private var finishContinuations: [CheckedContinuation<Void, Error>] = []

    public convenience init(
        fileURL: URL,
        confirmedSampleOffset: Int64,
        maximumPendingSamples: Int,
        checkpointHandler: @escaping CheckpointHandler,
        failureHandler: @escaping FailureHandler
    ) throws {
        try self.init(
            fileURL: fileURL,
            confirmedSampleOffset: confirmedSampleOffset,
            maximumPendingSamples: maximumPendingSamples,
            fileOperationHooks: .system,
            checkpointHandler: checkpointHandler,
            failureHandler: failureHandler)
    }

    init(
        fileURL: URL,
        confirmedSampleOffset: Int64,
        maximumPendingSamples: Int,
        fileOperationHooks: PCMJournalWriterFileOperationHooks,
        checkpointHandler: @escaping CheckpointHandler,
        failureHandler: @escaping FailureHandler
    ) throws {
        guard confirmedSampleOffset >= 0 else {
            throw PCMJournalWriterError.invalidConfiguration("The confirmed sample offset cannot be negative.")
        }
        guard maximumPendingSamples > 0 else {
            throw PCMJournalWriterError.invalidConfiguration("The pending sample limit must be positive.")
        }

        let confirmedByteOffset = confirmedSampleOffset.multipliedReportingOverflow(
            by: Int64(MemoryLayout<Float>.size))
        guard !confirmedByteOffset.overflow else {
            throw PCMJournalWriterError.invalidConfiguration("The confirmed sample offset is too large.")
        }

        if !FileManager.default.fileExists(atPath: fileURL.path) {
            guard FileManager.default.createFile(
                atPath: fileURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]) else {
                throw PCMJournalWriterError.fileOperation(
                    operation: "create",
                    message: "Could not create \(fileURL.lastPathComponent).")
            }
        }
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path)
        } catch {
            throw PCMJournalWriterError.fileOperation(
                operation: "protect",
                message: error.localizedDescription)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forUpdating: fileURL)
            let fileSize = try handle.seekToEnd()
            guard fileSize >= UInt64(confirmedByteOffset.partialValue) else {
                try handle.close()
                throw PCMJournalWriterError.invalidConfiguration(
                    "The confirmed checkpoint exceeds the journal file length.")
            }
            try handle.truncate(atOffset: UInt64(confirmedByteOffset.partialValue))
            try handle.seekToEnd()
        } catch let error as PCMJournalWriterError {
            throw error
        } catch {
            throw PCMJournalWriterError.fileOperation(
                operation: "open or truncate",
                message: error.localizedDescription)
        }

        self.fileHandle = handle
        self.fileOperationHooks = fileOperationHooks
        state = State(
            confirmedSampleOffset: confirmedSampleOffset,
            maximumPendingSamples: maximumPendingSamples)
        self.checkpointHandler = checkpointHandler
        self.failureHandler = failureHandler
        writerQueue = DispatchQueue(label: "cortexa.audio-journal.writer", qos: .utility)
    }

    /// Adds one normalized mono chunk. Overflow is returned synchronously so capture
    /// can stop rather than silently dropping data. This method never waits for disk I/O.
    public func enqueue(samples: [Float]) throws {
        try enqueue(samples: samples, confirmedBy: nil)
    }

    /// Enqueues samples reserved by `sampleBudget` at capture time. When a budget is
    /// supplied, its reservation must cover this exact batch; it is released only
    /// after file sync and checkpoint persistence both succeed.
    public func enqueue(samples: [Float], confirmedBy sampleBudget: PCMJournalSampleBudget?) throws {
        guard !samples.isEmpty else {
            throw PCMJournalWriterError.invalidConfiguration("Audio chunks cannot be empty.")
        }

        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        try state.reserve(samples.count)
        let littleEndianSamples = samples.map { $0.bitPattern.littleEndian }
        let bytes = littleEndianSamples.withUnsafeBytes { Data($0) }
        writerQueue.async { [self] in
            write(bytes, sampleCount: samples.count, sampleBudget: sampleBudget)
        }
    }

    /// Stops accepting chunks, waits for all accepted writes and closes the file.
    public func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var immediateResult: Result<Void, Error>?
            var scheduleFinish = false
            schedulingLock.lock()
            if let finishResult {
                immediateResult = finishResult
            } else {
                finishContinuations.append(continuation)
                if !finishRequested {
                    do {
                        try state.beginFinishing()
                        finishRequested = true
                        scheduleFinish = true
                    } catch {
                        finishContinuations.removeLast()
                        immediateResult = .failure(error)
                    }
                }
            }
            schedulingLock.unlock()

            if let immediateResult {
                continuation.resume(with: immediateResult)
            }
            guard scheduleFinish else { return }

            writerQueue.async { [self] in
                var closeFailure: PCMJournalWriterError?
                do {
                    try fileOperationHooks.synchronize(fileHandle, .finish)
                } catch {
                    closeFailure = PCMJournalWriterError.fileOperation(
                        operation: "finish sync",
                        message: error.localizedDescription)
                }
                do {
                    try fileOperationHooks.close(fileHandle)
                } catch {
                    if closeFailure == nil {
                        closeFailure = PCMJournalWriterError.fileOperation(
                            operation: "close",
                            message: error.localizedDescription)
                    }
                }
                let writeFailure = state.markClosed()
                let result: Result<Void, Error>
                if let closeFailure {
                    failureHandler(closeFailure)
                    result = .failure(closeFailure)
                } else if let writeFailure {
                    result = .failure(writeFailure)
                } else {
                    result = .success(())
                }
                schedulingLock.lock()
                finishResult = result
                let continuations = finishContinuations
                finishContinuations.removeAll(keepingCapacity: false)
                schedulingLock.unlock()
                continuations.forEach { $0.resume(with: result) }
            }
        }
    }

    private func write(
        _ bytes: Data,
        sampleCount: Int,
        sampleBudget: PCMJournalSampleBudget?
    ) {
        defer { state.release(samples: sampleCount) }
        guard let nextOffset = state.offset(afterWriting: sampleCount) else {
            return
        }

        do {
            try fileOperationHooks.write(fileHandle, bytes)
            try fileOperationHooks.synchronize(fileHandle, .afterWrite)
            let checkpoint = PCMJournalCheckpoint(sampleOffset: nextOffset)
            do {
                try checkpointHandler(checkpoint)
            } catch {
                throw PCMJournalWriterError.checkpointPersistenceFailed(error.localizedDescription)
            }
            state.markConfirmed(sampleOffset: nextOffset)
            sampleBudget?.confirm(sampleCount)
        } catch let error as PCMJournalWriterError {
            state.markFailed(error)
            sampleBudget?.fail()
            failureHandler(error)
        } catch {
            let failure = PCMJournalWriterError.fileOperation(
                operation: "write or sync",
                message: error.localizedDescription)
            state.markFailed(failure)
            sampleBudget?.fail()
            failureHandler(failure)
        }
    }
}

private final class State: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumPendingSamples: Int
    private var pendingSamples = 0
    private var confirmedSampleOffset: Int64
    private var failure: PCMJournalWriterError?
    private var stopError: PCMJournalWriterError?
    private var accepting = true
    private var finishRequested = false
    private var isClosed = false

    init(confirmedSampleOffset: Int64, maximumPendingSamples: Int) {
        self.confirmedSampleOffset = confirmedSampleOffset
        self.maximumPendingSamples = maximumPendingSamples
    }

    func reserve(_ sampleCount: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        guard accepting, !isClosed, failure == nil else {
            throw failure ?? stopError ?? PCMJournalWriterError.writerClosed
        }
        guard sampleCount <= maximumPendingSamples - pendingSamples else {
            let error = PCMJournalWriterError.bufferOverflow(
                maximumPendingSamples: maximumPendingSamples,
                requestedSamples: sampleCount)
            stopError = error
            accepting = false
            throw error
        }
        pendingSamples += sampleCount
    }

    func beginFinishing() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !finishRequested, !isClosed else {
            throw PCMJournalWriterError.writerClosed
        }
        finishRequested = true
        accepting = false
    }

    func offset(afterWriting sampleCount: Int) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil, !isClosed else { return nil }
        return confirmedSampleOffset + Int64(sampleCount)
    }

    func markConfirmed(sampleOffset: Int64) {
        lock.lock()
        confirmedSampleOffset = sampleOffset
        lock.unlock()
    }

    func markFailed(_ error: PCMJournalWriterError) {
        lock.lock()
        if failure == nil { failure = error }
        accepting = false
        lock.unlock()
    }

    func release(samples: Int) {
        lock.lock()
        pendingSamples = max(0, pendingSamples - samples)
        lock.unlock()
    }

    func markClosed() -> PCMJournalWriterError? {
        lock.lock()
        isClosed = true
        let failure = self.failure ?? stopError
        lock.unlock()
        return failure
    }
}
