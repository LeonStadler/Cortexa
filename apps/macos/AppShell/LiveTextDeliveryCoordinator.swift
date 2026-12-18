import Foundation

/// Mutable state owned by the live text delivery path. Callers should continue to serialize live
/// insertion work on the runtime's insertion queue; the lock protects snapshots used by stop and
/// lifecycle paths that read this state from other queues.
internal struct LiveTextDeliveryCoordinatorSnapshot {
    let target: LockedTextTarget?
    let sessionHadBoundTarget: Bool
    let latestPreview: String
    let isWaitingForTarget: Bool
}

/// Runtime-specific effects required by live text delivery. Keeping these as explicit ports lets
/// the coordinator own target rebinding and retry decisions without owning SessionCore or UI state.
internal struct LiveTextDeliveryOperations {
    let resolveAvailableTarget: () -> LockedTextTarget?
    let insertText: (
        _ text: String,
        _ target: LockedTextTarget,
        _ allowFallbackPaste: Bool,
        _ preservingPrefixLength: Int
    ) throws -> LockedTextTarget
    let updateTargetAvailability: (LockedTextTarget?) -> Void
    let publishTranscript: (String) -> Void
    let scheduleRetry: () -> Void
    let publishDiagnostic: (String) -> Void
    let abortSession: (String) -> Void
}

/// Owns the focused target and incremental preview lifecycle used by streaming dictation.
///
/// `insertLivePatch` and `retryPendingInsertion` are intended to be called on the runtime's
/// serialized insertion queue. Final transcript delivery remains in `FinalTranscriptDeliveryService`.
internal final class LiveTextDeliveryCoordinator {
    private let lock = NSLock()
    private let insertionService: StreamingTextInsertionService
    private var target: LockedTextTarget?
    private var sessionHadBoundTarget = false
    private var mayAcquireTarget = false
    private var hasReportedBoundTargetLoss = false
    private var latestPreview = ""
    /// The last text confirmed in the target can differ from a preview received while paused.
    private var lastInsertedText = ""
    private var resumeAfterFocusLoss = false
    private var isWaitingForTarget = false
    private var lastRecoverableInsertDiagnosticAt: Date?

    internal init(insertionService: StreamingTextInsertionService) {
        self.insertionService = insertionService
    }

    internal var state: LiveTextDeliveryCoordinatorSnapshot {
        lock.withLock {
            LiveTextDeliveryCoordinatorSnapshot(
                target: target,
                sessionHadBoundTarget: sessionHadBoundTarget,
                latestPreview: latestPreview,
                isWaitingForTarget: isWaitingForTarget)
        }
    }

    /// Binds the target captured during session startup and resets pending preview state.
    internal func begin(target: LockedTextTarget?) {
        lock.withLock {
            self.target = target
            sessionHadBoundTarget = target != nil
            mayAcquireTarget = target == nil
            hasReportedBoundTargetLoss = false
            latestPreview = ""
            lastInsertedText = ""
            isWaitingForTarget = target == nil
            lastRecoverableInsertDiagnosticAt = nil
        }
    }

    /// Updates the target after a final insertion path refreshes the same live target.
    internal func updateTarget(_ target: LockedTextTarget?) {
        lock.withLock {
            self.target = target
            if target != nil { sessionHadBoundTarget = true }
        }
    }

    internal func bindManualTarget(_ target: LockedTextTarget) -> String {
        lock.withLock {
            let pending = latestPreview
            var safeTarget = target
            safeTarget.permitsAutoSend = false
            self.target = safeTarget
            sessionHadBoundTarget = true
            mayAcquireTarget = false
            isWaitingForTarget = false
            latestPreview = ""
            lastInsertedText = ""
            return pending
        }
    }

    /// Updates the waiting projection when the final-delivery path waits for a new target.
    internal func setWaitingForTarget(_ isWaiting: Bool) {
        lock.withLock { isWaitingForTarget = isWaiting }
    }

    internal func disableAutomaticTargetAcquisition() {
        lock.withLock {
            mayAcquireTarget = false
            isWaitingForTarget = false
        }
    }

    internal func configureFocusRecovery(_ enabled: Bool) {
        lock.withLock { resumeAfterFocusLoss = enabled }
    }

    /// Stops retaining target or preview state when the active dictation session is cleaned up.
    internal func reset() {
        lock.withLock {
            target = nil
            sessionHadBoundTarget = false
            mayAcquireTarget = false
            hasReportedBoundTargetLoss = false
            latestPreview = ""
            isWaitingForTarget = false
            lastRecoverableInsertDiagnosticAt = nil
        }
    }

    /// Applies a new live transcript. A session that began without a target may acquire one;
    /// a session with a bound target never redirects text after that target is lost.
    internal func insertLivePatch(
        _ patchText: String,
        maximumMutableCharacterCount: Int,
        operations: LiveTextDeliveryOperations
    ) {
        guard !patchText.isEmpty else { return }

        var activeTarget = state.target
        if activeTarget == nil {
            guard lock.withLock({ mayAcquireTarget }) else {
                retainPreviewAfterBoundTargetLoss(patchText, operations: operations)
                return
            }
            activeTarget = operations.resolveAvailableTarget()
            guard activeTarget != nil else {
                markWaitingForTarget(patchText, operations: operations)
                return
            }
        }

        let currentState = state
        let preservingPrefixLength = currentState.target == nil
            ? 0
            : insertionService.streamingPreservedPrefixLength(
                previousText: lock.withLock { lastInsertedText },
                newText: patchText,
                maximumMutableCharacterCount: maximumMutableCharacterCount)

        if patchText == currentState.latestPreview, currentState.target != nil { return }

        guard let activeTarget else { return }
        do {
            let insertedTarget = try operations.insertText(
                patchText,
                activeTarget,
                activeTarget.prefersKeyboardInsertion,
                preservingPrefixLength)
            recordSuccessfulInsertion(insertedTarget, text: patchText, operations: operations)
        } catch {
            if lock.withLock({ resumeAfterFocusLoss }), !activeTarget.isFocused,
               isRecoverableInsertionFailure(error) {
                lock.withLock {
                    var safeTarget = activeTarget
                    safeTarget.permitsAutoSend = false
                    target = safeTarget
                    latestPreview = patchText
                    isWaitingForTarget = true
                }
                operations.publishTranscript(patchText)
                operations.scheduleRetry()
                return
            }
            updateTarget(nil)
            operations.updateTargetAvailability(nil)
            guard lock.withLock({ mayAcquireTarget }) else {
                guard isRecoverableInsertionFailure(error) else {
                    operations.abortSession("Streaming insert failed: \(error.localizedDescription)")
                    return
                }
                retainPreviewAfterBoundTargetLoss(patchText, operations: operations)
                return
            }
            do {
                guard var reboundTarget = operations.resolveAvailableTarget() else {
                    markWaitingForTarget(patchText, operations: operations)
                    return
                }
                reboundTarget = try operations.insertText(
                    patchText,
                    reboundTarget,
                    reboundTarget.prefersKeyboardInsertion,
                    preservingPrefixLength)
                recordSuccessfulInsertion(reboundTarget, text: patchText, operations: operations)
            } catch {
                if handleRecoverableInsertionFailure(error, patchText: patchText, operations: operations) {
                    return
                }
                operations.abortSession("Streaming insert failed: \(error.localizedDescription)")
            }
        }
    }

    /// Retries the latest preview after the caller has confirmed that this session is still active.
    /// The caller performs that session check on the insertion queue before invoking this method.
    internal func retryPendingInsertion(operations: LiveTextDeliveryOperations) {
        let pendingState = state
        guard pendingState.isWaitingForTarget, !pendingState.latestPreview.isEmpty else { return }
        let resolvedTarget: LockedTextTarget
        if let original = pendingState.target {
            guard original.isFocused else { return }
            guard original.isUnchanged else {
                retainPreviewAfterBoundTargetLoss(pendingState.latestPreview, operations: operations)
                return
            }
            resolvedTarget = original
        } else {
            guard let found = operations.resolveAvailableTarget() else { return }
            resolvedTarget = found
        }

        do {
            let insertedTarget = try operations.insertText(
                pendingState.latestPreview,
                resolvedTarget,
                true,
                0)
            recordSuccessfulInsertion(insertedTarget, text: pendingState.latestPreview, operations: operations)
            operations.publishDiagnostic(
                "Textziel erkannt. Der aktuelle Streaming-Text wird jetzt eingefügt.")
        } catch {
            // Keep the latest preview and waiting state. The target may become available again.
        }
    }

    private func markWaitingForTarget(
        _ text: String,
        operations: LiveTextDeliveryOperations
    ) {
        lock.withLock {
            isWaitingForTarget = true
            latestPreview = text
        }
        operations.publishTranscript(text)
        operations.scheduleRetry()
    }

    private func recordSuccessfulInsertion(
        _ target: LockedTextTarget,
        text: String,
        operations: LiveTextDeliveryOperations
    ) {
        var updatedTarget = target
        updatedTarget.insertedLength = text.utf16.count
        lock.withLock {
            self.target = updatedTarget
            sessionHadBoundTarget = true
            mayAcquireTarget = false
            isWaitingForTarget = false
            latestPreview = text
            lastInsertedText = text
        }
        operations.updateTargetAvailability(updatedTarget)
        operations.publishTranscript(text)
    }

    private func retainPreviewAfterBoundTargetLoss(
        _ text: String,
        operations: LiveTextDeliveryOperations
    ) {
        let shouldPublishDiagnostic = lock.withLock { () -> Bool in
            let shouldPublish = !hasReportedBoundTargetLoss
            hasReportedBoundTargetLoss = true
            target = nil
            mayAcquireTarget = false
            isWaitingForTarget = false
            latestPreview = text
            return shouldPublish
        }
        operations.updateTargetAvailability(nil)
        operations.publishTranscript(text)
        if shouldPublishDiagnostic {
            operations.publishDiagnostic(
                "Das ursprüngliche Textfeld ist nicht mehr verfügbar. Der Text bleibt in der History; zum Einfügen bitte ein Ziel ausdrücklich auswählen.")
        }
    }

    private func handleRecoverableInsertionFailure(
        _ error: Error,
        patchText: String,
        operations: LiveTextDeliveryOperations
    ) -> Bool {
        guard isRecoverableInsertionFailure(error) else { return false }
        lock.withLock {
            target = nil
            isWaitingForTarget = true
            latestPreview = patchText
        }
        operations.updateTargetAvailability(nil)
        operations.publishTranscript(patchText)
        operations.scheduleRetry()

        let shouldPublishDiagnostic = lock.withLock { () -> Bool in
            let now = Date()
            if let lastRecoverableInsertDiagnosticAt,
                now.timeIntervalSince(lastRecoverableInsertDiagnosticAt) < 1.5
            {
                return false
            }
            lastRecoverableInsertDiagnosticAt = now
            return true
        }
        if shouldPublishDiagnostic {
            operations.publishDiagnostic(
                "Streaming wartet auf ein geeignetes Textfeld. Der bisherige Text bleibt erhalten.")
        }
        return true
    }

    private func isRecoverableInsertionFailure(_ error: Error) -> Bool {
        guard let runtimeError = error as? DictationRuntimeError else { return false }
        switch runtimeError {
        case .focusedElementUnavailable, .unsupportedTextTarget, .unsafePasteFallback:
            return true
        default:
            return false
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
