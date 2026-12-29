import Foundation

/// Coordinates cooperative task cancellation with an active local ASR CLI process.
///
/// The process is stopped with progressively stronger signals on a dedicated queue so
/// that cancellation callbacks and Swift's cooperative executors never wait for it.
final class ASRProcessCancellationControl: @unchecked Sendable {
    private static let terminationQueue = DispatchQueue(
        label: "cortexa.asr-process-termination",
        qos: .userInitiated,
        attributes: .concurrent)

    private let lock = NSLock()
    private var cancelled = false
    #if os(macOS)
    private var process: Process?
    private var terminationSemaphore: DispatchSemaphore?

    func prepare(process: Process, terminationSemaphore: DispatchSemaphore) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        self.process = process
        self.terminationSemaphore = terminationSemaphore
        return true
    }

    func processDidStart() {
        lock.lock()
        let shouldStop = cancelled
        let process = self.process
        lock.unlock()
        if shouldStop, let process, process.isRunning {
            process.interrupt()
        }
    }
    #endif

    func cancel() {
        lock.lock()
        cancelled = true
        #if os(macOS)
        let process = self.process
        let terminationSemaphore = self.terminationSemaphore
        #endif
        lock.unlock()

        #if os(macOS)
        guard let process, let terminationSemaphore else { return }
        if process.isRunning {
            process.interrupt()
        }
        Self.terminationQueue.async {
            guard terminationSemaphore.wait(timeout: .now() + 1) == .timedOut else { return }
            if process.isRunning {
                process.terminate()
            }
            guard terminationSemaphore.wait(timeout: .now() + 1) == .timedOut else { return }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = terminationSemaphore.wait(timeout: .now() + 1)
            }
        }
        #endif
    }

    func throwIfCancelled() throws {
        lock.lock()
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { throw CancellationError() }
    }
}
