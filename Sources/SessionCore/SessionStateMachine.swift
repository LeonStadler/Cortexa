import Foundation

public enum SessionMode: String, Sendable {
    case finalizeInsert
    case streamingInsert
}

public enum SessionState: Equatable, Sendable {
    case idle
    case armingTarget
    case recording
    case transcribingStreaming
    case finalizing
    case inserting
    case completed
    case cancelled
    case error(recoverable: Bool, message: String)

    public var isRunning: Bool {
        switch self {
        case .recording, .transcribingStreaming, .finalizing, .inserting:
            return true
        default:
            return false
        }
    }

    public var isStarting: Bool {
        self == .armingTarget
    }

    public var allowsFinalizationWork: Bool {
        self == .finalizing || self == .inserting
    }

    public var isAbortable: Bool {
        if isStarting || isRunning { return true }
        if case .error(recoverable: true, _) = self { return true }
        return false
    }
}

public enum SessionEvent: Sendable {
    case startRequested(sessionID: UUID, mode: SessionMode)
    case targetCaptured(sessionID: UUID, bindingID: UUID)
    case targetAvailabilityChanged(sessionID: UUID, bindingID: UUID?)
    case modeResolved(sessionID: UUID, mode: SessionMode)
    case recordingStarted(sessionID: UUID)
    case audioChunk(sessionID: UUID)
    case partialSegment(sessionID: UUID, text: String)
    case stableCommit(sessionID: UUID, committedPrefix: String, tail: String)
    case stopRequested(sessionID: UUID)
    case cancelRequested(sessionID: UUID)
    case finalSegment(sessionID: UUID, text: String)
    case insertSucceeded(sessionID: UUID, operationID: UUID)
    case insertFailed(sessionID: UUID, operationID: UUID, reason: String)
    case permissionChanged(sessionID: UUID, granted: Bool)
    case audioInterrupted(sessionID: UUID, reason: String)
    case sessionFailed(sessionID: UUID, reason: String)
}

public enum SessionEventDisposition: Equatable, Sendable {
    case applied
    case ignoredStaleSession
    case ignoredInvalidTransition
}

public struct SessionSnapshot: Sendable {
    public let sessionID: UUID?
    public let state: SessionState
    public let mode: SessionMode?
    public let targetBindingID: UUID?
    public let committedText: String
    public let uncommittedTail: String

    /// True while a start is being prepared or a running session can accept a user command.
    public var hasActiveCommandSession: Bool {
        state.isStarting || state.isRunning
    }

    public func acceptsStartTask(sessionID: UUID) -> Bool {
        self.sessionID == sessionID && state.isStarting
    }

    public init(
        sessionID: UUID?,
        state: SessionState,
        mode: SessionMode?,
        targetBindingID: UUID?,
        committedText: String,
        uncommittedTail: String
    ) {
        self.sessionID = sessionID
        self.state = state
        self.mode = mode
        self.targetBindingID = targetBindingID
        self.committedText = committedText
        self.uncommittedTail = uncommittedTail
    }
}

public struct TranscriptionSessionStateMachine: Sendable {
    public private(set) var state: SessionState = .idle
    public private(set) var sessionID: UUID?
    public private(set) var mode: SessionMode?
    public private(set) var targetBindingID: UUID?
    public private(set) var committedText: String = ""
    public private(set) var uncommittedTail: String = ""

    private var insertedOperationIDs: Set<UUID> = []

    public init() {}

    @discardableResult
    public mutating func handle(_ event: SessionEvent) -> SessionEventDisposition {
        if case let .startRequested(eventSessionID, requestedMode) = event {
            guard state == .idle else { return .ignoredInvalidTransition }
            sessionID = eventSessionID
            mode = requestedMode
            targetBindingID = nil
            committedText = ""
            uncommittedTail = ""
            insertedOperationIDs.removeAll()
            state = .armingTarget
            return .applied
        }

        guard let activeSessionID = sessionID, event.sessionID == activeSessionID else {
            return .ignoredStaleSession
        }

        switch event {
        case .startRequested:
            return .ignoredInvalidTransition

        case let .targetCaptured(_, bindingID):
            guard state == .armingTarget else { return .ignoredInvalidTransition }
            targetBindingID = bindingID
            state = .recording

        case let .targetAvailabilityChanged(_, bindingID):
            guard state == .armingTarget || state == .recording
                || state == .transcribingStreaming else { return .ignoredInvalidTransition }
            targetBindingID = bindingID

        case let .modeResolved(_, resolvedMode):
            guard state == .armingTarget else { return .ignoredInvalidTransition }
            mode = resolvedMode

        case .recordingStarted:
            guard state == .armingTarget else { return .ignoredInvalidTransition }
            state = .recording

        case .audioChunk:
            guard state == .recording || state == .transcribingStreaming else {
                return .ignoredInvalidTransition
            }
            if mode == .streamingInsert { state = .transcribingStreaming }

        case let .partialSegment(_, text):
            guard state == .transcribingStreaming else { return .ignoredInvalidTransition }
            uncommittedTail = text

        case let .stableCommit(_, committedPrefix, tail):
            guard state == .transcribingStreaming else { return .ignoredInvalidTransition }
            if committedPrefix.count >= committedText.count,
               committedPrefix.hasPrefix(committedText) {
                committedText = committedPrefix
            }
            uncommittedTail = tail

        case .stopRequested:
            guard state == .recording || state == .transcribingStreaming else {
                return .ignoredInvalidTransition
            }
            state = .finalizing

        case .cancelRequested:
            guard state == .armingTarget || state == .recording
                || state == .transcribingStreaming || state == .finalizing else {
                return .ignoredInvalidTransition
            }
            state = .cancelled

        case let .finalSegment(_, text):
            guard state == .finalizing else { return .ignoredInvalidTransition }
            if mode == .streamingInsert {
                uncommittedTail = text
            } else {
                committedText = text
                uncommittedTail = ""
            }
            state = .inserting

        case let .insertSucceeded(_, operationID):
            guard state == .inserting, !insertedOperationIDs.contains(operationID) else {
                return .ignoredInvalidTransition
            }
            insertedOperationIDs.insert(operationID)
            state = .completed

        case let .insertFailed(_, operationID, reason):
            guard state == .inserting, !insertedOperationIDs.contains(operationID) else {
                return .ignoredInvalidTransition
            }
            insertedOperationIDs.insert(operationID)
            state = .error(recoverable: true, message: reason)

        case let .permissionChanged(_, granted):
            guard state == .armingTarget || state == .recording
                || state == .transcribingStreaming || state == .finalizing else {
                return .ignoredInvalidTransition
            }
            if !granted {
                state = .error(recoverable: true, message: "Required permission was revoked")
            }

        case let .audioInterrupted(_, reason):
            guard state == .recording || state == .transcribingStreaming else {
                return .ignoredInvalidTransition
            }
            state = .error(recoverable: true, message: "Audio interruption: \(reason)")

        case let .sessionFailed(_, reason):
            guard state == .armingTarget || state == .recording
                || state == .transcribingStreaming || state == .finalizing else {
                return .ignoredInvalidTransition
            }
            state = .error(recoverable: true, message: reason)
        }

        return .applied
    }

    public mutating func reset() {
        state = .idle
        sessionID = nil
        mode = nil
        targetBindingID = nil
        committedText = ""
        uncommittedTail = ""
        insertedOperationIDs.removeAll()
    }

    public func snapshot() -> SessionSnapshot {
        SessionSnapshot(
            sessionID: sessionID,
            state: state,
            mode: mode,
            targetBindingID: targetBindingID,
            committedText: committedText,
            uncommittedTail: uncommittedTail
        )
    }
}

private extension SessionEvent {
    var sessionID: UUID? {
        switch self {
        case let .startRequested(sessionID, _),
             let .targetCaptured(sessionID, _),
             let .targetAvailabilityChanged(sessionID, _),
             let .modeResolved(sessionID, _),
             let .recordingStarted(sessionID),
             let .audioChunk(sessionID),
             let .partialSegment(sessionID, _),
             let .stableCommit(sessionID, _, _),
             let .stopRequested(sessionID),
             let .cancelRequested(sessionID),
             let .finalSegment(sessionID, _),
             let .insertSucceeded(sessionID, _),
             let .insertFailed(sessionID, _, _),
             let .permissionChanged(sessionID, _),
             let .audioInterrupted(sessionID, _),
             let .sessionFailed(sessionID, _):
            return sessionID
        }
    }
}
