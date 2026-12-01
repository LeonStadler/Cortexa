import AudioCore
import Foundation

/// Keeps transient capture samples bounded and serializes producer/flush access.
final class PCMJournalAppendBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let batchSampleCount: Int
    private var samples: [Float] = []

    init(batchSampleCount: Int) {
        precondition(batchSampleCount > 0)
        self.batchSampleCount = batchSampleCount
        samples.reserveCapacity(batchSampleCount)
    }

    func append(_ incomingSamples: [Float], to writer: PCMJournalWriter) throws {
        lock.lock()
        defer { lock.unlock() }

        var sourceOffset = 0
        while sourceOffset < incomingSamples.count {
            if samples.count == batchSampleCount {
                try writer.enqueue(samples: samples)
                samples.removeAll(keepingCapacity: true)
            }
            let availableCapacity = batchSampleCount - samples.count
            let sampleCount = min(availableCapacity, incomingSamples.count - sourceOffset)
            let sourceEnd = sourceOffset + sampleCount
            samples.append(contentsOf: incomingSamples[sourceOffset..<sourceEnd])
            sourceOffset = sourceEnd
            if samples.count == batchSampleCount {
                try writer.enqueue(samples: samples)
                samples.removeAll(keepingCapacity: true)
            }
        }
    }

    func flush(to writer: PCMJournalWriter) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !samples.isEmpty else { return }
        try writer.enqueue(samples: samples)
        samples.removeAll(keepingCapacity: true)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        samples.removeAll(keepingCapacity: true)
    }
}
