import AudioCore
import Foundation

/// Owns the live PCM writer, its bounded enqueue buffer, and asynchronous finish lifecycle.
final class PCMJournalRecordingStore: @unchecked Sendable {
    typealias FailureHandler = @Sendable (Error, UUID, UUID) -> Void

    private let lock = NSLock()
    private let audioProcessingQueue: AudioProcessingQueue
    // Checkpoint at 250 ms intervals so the one-second capture budget has headroom
    // for queued writes and checkpoint latency instead of filling before its first commit.
    private let appendBuffer = PCMJournalAppendBuffer(batchSampleCount: 4_000)
    private var activeJobID: UUID?
    private var activeSessionID: UUID?
    private var writer: PCMJournalWriter?
    private var writerLease: AudioJournalWriteLease?
    private var writerFailure: PCMJournalWriterError?
    private var finishTask: Task<Void, Error>?
    private var sessionFinishTask: Task<Void, Never>?
    private var sessionFinishID: UUID?

    init(audioProcessingQueue: AudioProcessingQueue) {
        self.audioProcessingQueue = audioProcessingQueue
    }

    var hasOpenJournal: Bool {
        withLock { writer != nil }
    }

    func start(
        jobID: UUID,
        attemptID: UUID,
        sessionID: UUID,
        journalURL: URL,
        checkpointHandler: @escaping @Sendable (Int64) throws -> Void,
        failureHandler: @escaping FailureHandler,
        writerLease: AudioJournalWriteLease?
    ) throws {
        try withLock {
            guard activeSessionID == nil, writer == nil, sessionFinishTask == nil else {
                throw PCMJournalWriterError.invalidConfiguration("An audio journal session is already active or finishing.")
            }
            activeJobID = jobID
            activeSessionID = sessionID
            writerFailure = nil
            appendBuffer.clear()
            do {
                // Initialization does not invoke callbacks. Publish the writer before
                // finish can inspect the reservation.
                writer = try PCMJournalWriter(
                    fileURL: journalURL,
                    confirmedSampleOffset: 0,
                    maximumPendingSamples: 16_000,
                    checkpointHandler: { checkpoint in
                        try checkpointHandler(checkpoint.sampleOffset)
                    },
                    failureHandler: { [weak self] error in
                        self?.recordFailure(error, jobID: jobID, sessionID: sessionID, handler: failureHandler)
                    })
                finishTask = nil
                self.writerLease = writerLease
            } catch {
                activeJobID = nil
                activeSessionID = nil
                writerFailure = nil
                throw error
            }
        }
    }

    func append(sessionID: UUID, samples: [Float]) throws {
        try append(sessionID: sessionID, samples: samples, sampleBudget: nil)
    }

    func append(sessionID: UUID, samples: [Float], sampleBudget: PCMJournalSampleBudget?) throws {
        let currentWriter = withLock { () -> PCMJournalWriter? in
            guard activeSessionID == sessionID else { return nil }
            return writer
        }
        guard let currentWriter else { throw PCMJournalWriterError.writerClosed }
        try appendBuffer.append(samples, to: currentWriter, sampleBudget: sampleBudget)
    }

    func flush() throws {
        guard let currentWriter = withLock({ writer }) else { return }
        try appendBuffer.flush(to: currentWriter)
    }

    func clearBufferedSamples() {
        appendBuffer.clear()
    }

    func finish() async throws {
        let task = withLock { () -> Task<Void, Error>? in
            if let finishTask { return finishTask }
            guard let currentWriter = writer else { return nil }
            let task = Task { [self] in
                var failures: [String] = []
                do {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        audioProcessingQueue.enqueue { [self] in
                            do {
                                try flush()
                                continuation.resume()
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                } catch {
                    failures.append(error.localizedDescription)
                }
                do {
                    try await currentWriter.finish()
                } catch {
                    failures.append(error.localizedDescription)
                }
                withLock {
                    if writer === currentWriter { writer = nil }
                    writerLease?.release()
                    writerLease = nil
                }
                if let writerFailure = withLock({ writerFailure }),
                   !failures.contains(writerFailure.localizedDescription) {
                    failures.append(writerFailure.localizedDescription)
                }
                guard failures.isEmpty else {
                    throw NSError(
                        domain: "DictationRuntime.AudioJournal",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: " | ")])
                }
            }
            finishTask = task
            return task
        }
        try await task?.value
    }

    func finishAndClearSession(
        sessionID: UUID,
        onError: @escaping @Sendable (Error) -> Void,
        onSessionCleared: @escaping @Sendable () -> Void
    ) {
        withLock {
            guard activeSessionID == sessionID, sessionFinishTask == nil else { return }
            sessionFinishID = sessionID
            sessionFinishTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    let shouldClearSession = self.withLock { () -> Bool in
                        guard self.sessionFinishID == sessionID else { return false }
                        if self.activeSessionID == sessionID {
                            self.activeJobID = nil
                            self.activeSessionID = nil
                            self.writerFailure = nil
                        }
                        self.sessionFinishTask = nil
                        self.sessionFinishID = nil
                        return true
                    }
                    if shouldClearSession { onSessionCleared() }
                }
                do {
                    try await self.finish()
                } catch {
                    if self.withLock({ self.activeSessionID == sessionID }) { onError(error) }
                }
            }
        }
    }

    func waitForFinish() async {
        let task = withLock { sessionFinishTask }
        await task?.value
    }

    private func recordFailure(
        _ error: PCMJournalWriterError,
        jobID: UUID,
        sessionID: UUID,
        handler: FailureHandler
    ) {
        let isCurrent = withLock { () -> Bool in
            guard activeJobID == jobID, activeSessionID == sessionID else { return false }
            writerFailure = error
            return true
        }
        guard isCurrent else { return }
        handler(error, jobID, sessionID)
    }

    private func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }
}
