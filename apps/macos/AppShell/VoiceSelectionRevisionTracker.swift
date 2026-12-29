struct VoiceSelectionRevisionTracker {
    private(set) var current: UInt64 = 0

    mutating func recordChange<Value: Equatable>(from oldValue: Value, to newValue: Value) {
        guard oldValue != newValue else { return }
        current &+= 1
    }

    func isCurrent(_ revision: UInt64) -> Bool {
        current == revision
    }
}
