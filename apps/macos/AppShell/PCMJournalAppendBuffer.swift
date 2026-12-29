import AudioCore
import Foundation

/// Keeps transient capture samples bounded and serializes producer/flush access.
final class PCMJournalAppendBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let batchSampleCount: Int
    private var samples: [Float] = []
    private var sampleBudget: PCMJournalSampleBudget?

    init(batchSampleCount: Int) {
        precondition(batchSampleCount > 0)
        self.batchSampleCount = batchSampleCount
        samples.reserveCapacity(batchSampleCount)
    }

    func append(
        _ incomingSamples: [Float],
        to writer: PCMJournalWriter,
        sampleBudget: PCMJournalSampleBudget?
    ) throws {
        lock.lock()
        defer { lock.unlock() }

        if !samples.isEmpty {
            precondition(self.sampleBudget === sampleBudget, "A journal append buffer cannot mix session budgets.")
        }
        self.sampleBudget = sampleBudget

        var sourceOffset = 0
        while sourceOffset < incomingSamples.count {
            if samples.count == batchSampleCount {
                try writer.enqueue(samples: samples, confirmedBy: self.sampleBudget)
                samples.removeAll(keepingCapacity: true)
            }
            let availableCapacity = batchSampleCount - samples.count
            let sampleCount = min(availableCapacity, incomingSamples.count - sourceOffset)
            let sourceEnd = sourceOffset + sampleCount
            samples.append(contentsOf: incomingSamples[sourceOffset..<sourceEnd])
            sourceOffset = sourceEnd
            if samples.count == batchSampleCount {
                try writer.enqueue(samples: samples, confirmedBy: self.sampleBudget)
                samples.removeAll(keepingCapacity: true)
            }
        }
    }

    func flush(to writer: PCMJournalWriter) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !samples.isEmpty else { return }
        try writer.enqueue(samples: samples, confirmedBy: sampleBudget)
        samples.removeAll(keepingCapacity: true)
        self.sampleBudget = nil
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        samples.removeAll(keepingCapacity: true)
        sampleBudget = nil
    }
}
