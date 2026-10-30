struct BoundedAudioWindow {
    private var storage: [Float]
    private var next = 0
    private(set) var count = 0

    init(capacity: Int) {
        precondition(capacity > 0)
        storage = [Float](repeating: 0, count: capacity)
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard let source = samples.baseAddress, !samples.isEmpty else { return }
        let capacity = storage.count
        if samples.count >= capacity {
            storage.withUnsafeMutableBufferPointer { destination in
                destination.baseAddress!.update(from: source.advanced(by: samples.count - capacity), count: capacity)
            }
            next = 0
            count = capacity
            return
        }
        let first = min(samples.count, capacity - next)
        storage.withUnsafeMutableBufferPointer { destination in
            destination.baseAddress!.advanced(by: next).update(from: source, count: first)
            if first < samples.count {
                destination.baseAddress!.update(from: source.advanced(by: first), count: samples.count - first)
            }
        }
        next = (next + samples.count) % capacity
        count = min(count + samples.count, capacity)
    }

    func snapshot() -> [Float] {
        guard count == storage.count else { return Array(storage.prefix(count)) }
        return Array(storage[next...]) + Array(storage[..<next])
    }
}
