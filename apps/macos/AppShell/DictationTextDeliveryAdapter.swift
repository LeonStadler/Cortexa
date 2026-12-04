import Foundation

/// Keeps macOS text target, clipboard, and insertion effects outside the dictation runtime.
/// Session and presentation state remain owned by their callers and are supplied through ports.
internal struct DictationTextDeliveryAdapter {
    static let pendingInsertionTimeoutNanoseconds: UInt64 = 5_000_000_000
    static let pendingInsertionPollNanoseconds: UInt64 = 150_000_000

    private let focusedTargetService: FocusedTextTargetService
    private let insertionService: StreamingTextInsertionService
    private let finalDeliveryService: FinalTranscriptDeliveryService
    private let liveDeliveryCoordinator: LiveTextDeliveryCoordinator
    private let currentOptions: () -> DictationStartOptions?
    private let setWaitingForInsertionTarget: (Bool) -> Void
    private let updateLiveTarget: (LockedTextTarget?) -> Void
    private let copyTranscriptToClipboard: (String) -> Void
    private let isAccessibilityTrusted: () -> Bool
    private let publishDiagnostic: (String) -> Void
    private let publishDebug: (String) -> Void

    init(
        focusedTargetService: FocusedTextTargetService,
        insertionService: StreamingTextInsertionService,
        finalDeliveryService: FinalTranscriptDeliveryService,
        liveDeliveryCoordinator: LiveTextDeliveryCoordinator,
        currentOptions: @escaping () -> DictationStartOptions?,
        setWaitingForInsertionTarget: @escaping (Bool) -> Void,
        updateLiveTarget: @escaping (LockedTextTarget?) -> Void,
        copyTranscriptToClipboard: @escaping (String) -> Void,
        isAccessibilityTrusted: @escaping () -> Bool,
        publishDiagnostic: @escaping (String) -> Void,
        publishDebug: @escaping (String) -> Void
    ) {
        self.focusedTargetService = focusedTargetService
        self.insertionService = insertionService
        self.finalDeliveryService = finalDeliveryService
        self.liveDeliveryCoordinator = liveDeliveryCoordinator
        self.currentOptions = currentOptions
        self.setWaitingForInsertionTarget = setWaitingForInsertionTarget
        self.updateLiveTarget = updateLiveTarget
        self.copyTranscriptToClipboard = copyTranscriptToClipboard
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.publishDiagnostic = publishDiagnostic
        self.publishDebug = publishDebug
    }

    func captureFocusedTextTarget() throws -> LockedTextTarget {
        try focusedTargetService.captureFocusedTextTarget()
    }

    func resolveAvailableTextTarget() -> LockedTextTarget? {
        focusedTargetService.resolveAvailableTextTarget(
            currentTarget: liveDeliveryCoordinator.state.target,
            captureFocusedTextTarget: { try captureFocusedTextTarget() },
            captureFocusedTargetForPasteFallback: {
                focusedTargetService.captureFocusedTargetForPasteFallback()
            },
            refreshLockedTextTarget: { try focusedTargetService.refreshLockedTextTarget($0) }
        )
    }

    func waitForAvailableTextTarget(timeoutNanoseconds: UInt64) async -> LockedTextTarget? {
        await focusedTargetService.waitForAvailableTextTarget(
            timeoutNanoseconds: timeoutNanoseconds,
            pollNanoseconds: Self.pendingInsertionPollNanoseconds,
            resolveAvailableTextTarget: { resolveAvailableTextTarget() }
        )
    }

    func deliverFinalText(_ finalText: String) async -> FinalTranscriptDeliveryOutcome {
        await finalDeliveryService.deliverFinalText(
            finalText,
            currentOptions: currentOptions(),
            activeStreamingTarget: liveDeliveryCoordinator.state.target,
            sessionHadBoundTarget: liveDeliveryCoordinator.state.sessionHadBoundTarget,
            isAccessibilityTrusted: isAccessibilityTrusted,
            resolveAvailableTextTarget: { resolveAvailableTextTarget() },
            waitForAvailableTextTarget: { timeout in
                await waitForAvailableTextTarget(timeoutNanoseconds: timeout)
            },
            setWaitingForInsertionTarget: setWaitingForInsertionTarget,
            copyTranscriptToClipboard: copyTranscriptToClipboard,
            insertFinalText: { text, target, options, allowFallbackPaste in
                try insertFinalText(
                    text,
                    into: target,
                    options: options,
                    allowFallbackPaste: allowFallbackPaste)
            },
            replaceLiveText: { text, target, options, allowFallbackPaste in
                try replaceLiveTextWithFinalResult(
                    text,
                    in: target,
                    options: options,
                    allowFallbackPaste: allowFallbackPaste)
            },
            publishDiagnostic: publishDiagnostic,
            publishFinalDeliveryMetrics: publishFinalDeliveryMetrics,
            pendingInsertionTimeoutNanoseconds: Self.pendingInsertionTimeoutNanoseconds
        )
    }

    func insertLiveText(
        _ text: String,
        into target: LockedTextTarget,
        allowFallbackPaste: Bool,
        preservingPrefixLength: Int
    ) throws -> LockedTextTarget {
        let restoreClipboardAfterPaste = currentOptions()?.restoreClipboardAfterPaste ?? true
        var updatedTarget = target
        _ = try insertionService.replaceInsertedText(
            text,
            in: target,
            allowFallbackPaste: allowFallbackPaste,
            preservingPrefixLength: preservingPrefixLength,
            restoreClipboardAfterPaste: restoreClipboardAfterPaste,
            onTargetUpdated: { updatedTarget = $0 })
        return updatedTarget
    }

    private func replaceInsertedText(
        _ text: String,
        in lockedTarget: LockedTextTarget,
        allowFallbackPaste: Bool,
        preservingPrefixLength: Int
    ) throws -> (path: String, clipboardRestoreScheduled: Bool) {
        try insertionService.replaceInsertedText(
            text,
            in: lockedTarget,
            allowFallbackPaste: allowFallbackPaste,
            preservingPrefixLength: preservingPrefixLength,
            restoreClipboardAfterPaste: currentOptions()?.restoreClipboardAfterPaste ?? true
        ) { updatedTarget in
            updateLiveTarget(updatedTarget)
        }
    }

    private func insertFinalText(
        _ text: String,
        into lockedTarget: LockedTextTarget,
        options: DictationStartOptions,
        allowFallbackPaste: Bool
    ) throws -> FinalInsertionMetrics {
        try insertionService.insertFinalText(
            text,
            into: lockedTarget,
            options: options,
            allowFallbackPaste: allowFallbackPaste,
            onTargetUpdated: { updatedTarget in
                updateLiveTarget(updatedTarget)
            }
        )
    }

    private func replaceLiveTextWithFinalResult(
        _ text: String,
        in lockedTarget: LockedTextTarget,
        options: DictationStartOptions,
        allowFallbackPaste: Bool
    ) throws -> FinalInsertionMetrics {
        let insertion = try replaceInsertedText(
            text,
            in: lockedTarget,
            allowFallbackPaste: allowFallbackPaste,
            preservingPrefixLength: 0)
        var autoSent = false
        if options.autoSendAfterPaste {
            try insertionService.sendReturnKey(for: lockedTarget)
            autoSent = true
        }
        return FinalInsertionMetrics(
            path: insertion.path,
            clipboardRestoreScheduled: insertion.clipboardRestoreScheduled,
            autoSent: autoSent)
    }

    private func publishFinalDeliveryMetrics(_ metrics: FinalInsertionMetrics) {
        publishDebug(
            "dictation.final_delivery path=\(metrics.path) clipboardRestoreScheduled=\(metrics.clipboardRestoreScheduled) autoSent=\(metrics.autoSent)")
    }
}
