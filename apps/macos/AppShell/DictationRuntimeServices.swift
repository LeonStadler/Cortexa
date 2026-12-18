import AIProcessingCore
import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import Foundation
import TextTargetMac

private func runOnMainThread<T>(_ work: () throws -> T) rethrows -> T {
    if Thread.isMainThread {
        return try work()
    }

    return try DispatchQueue.main.sync(execute: work)
}

internal typealias LockedTextTarget = AXTextBinding

internal struct FinalInsertionMetrics {
    let path: String
    let clipboardRestoreScheduled: Bool
    let autoSent: Bool
}

private struct PartialKeyboardInsertionError: LocalizedError {
    let underlying: Error

    var errorDescription: String? { underlying.localizedDescription }
}

internal struct RuntimePermissionService {
    func requestMicrophonePermission() async -> Bool {
        #if os(macOS)
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .authorized {
                return true
            }
        #endif

        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    func requestAccessibilityPermission(promptIfNeeded: Bool) -> Bool {
        AXTextAccess.isTrusted(promptIfNeeded: promptIfNeeded)
    }
}

internal struct FocusedTextTargetService {
    func captureFocusedTextTarget() throws -> LockedTextTarget {
        guard let binding = try AXTextTargetResolver().snapshotFocusedTarget().binding
        else { throw DictationRuntimeError.focusedElementUnavailable }
        return binding
    }

    func resolveAvailableTextTarget() -> LockedTextTarget? {
        // Absence of a suitable field is a normal condition during dictation.
        try? captureFocusedTextTarget()
    }
}

internal struct StreamingTextInsertionService {
    func streamingPreservedPrefixLength(
        previousText: String, newText: String, maximumMutableCharacterCount: Int
    ) -> Int {
        guard !previousText.isEmpty, !newText.isEmpty else { return 0 }

        let commonPrefixLength = sharedPrefixLength(previousText, newText)
        let hardFloor = max(0, previousText.count - max(0, maximumMutableCharacterCount))
        return min(newText.count, max(commonPrefixLength, hardFloor))
    }

    func replaceInsertedText(
        _ text: String,
        in lockedTarget: LockedTextTarget,
        allowFallbackPaste: Bool,
        preservingPrefixLength: Int = 0,
        restoreClipboardAfterPaste: Bool,
        onTargetUpdated: (LockedTextTarget) -> Void
    ) throws -> (path: String, clipboardRestoreScheduled: Bool) {
        try runOnMainThread {
            let result = try lockedTarget.replacing(
                text, allowPaste: allowFallbackPaste, restoreClipboard: restoreClipboardAfterPaste,
                preservingPrefixLength: preservingPrefixLength)
            onTargetUpdated(result.target)
            return (result.path, result.restoreScheduled)
        }
    }

    func insertFinalText(
        _ text: String,
        into lockedTarget: LockedTextTarget,
        options: DictationStartOptions,
        allowFallbackPaste: Bool,
        onTargetUpdated: (LockedTextTarget) -> Void
    ) throws -> FinalInsertionMetrics {
        let insertion: (path: String, clipboardRestoreScheduled: Bool)
        if options.simulateKeypresses {
            do {
                try simulateKeyboardInsertion(text, into: lockedTarget)
                insertion = ("simulatedKeypresses", false)
            } catch {
                guard mayAttemptPasteFallback(after: error) else { throw error }
                if allowFallbackPaste {
                    let clipboardRestoreScheduled = try lockedTarget.paste(
                        text, range: lockedTarget.selection,
                        restoreClipboard: options.restoreClipboardAfterPaste
                    )
                    insertion = ("clipboardPaste", clipboardRestoreScheduled)
                } else {
                    throw error
                }
            }
        } else {
            insertion = try replaceInsertedText(
                text,
                in: lockedTarget,
                allowFallbackPaste: allowFallbackPaste,
                restoreClipboardAfterPaste: options.restoreClipboardAfterPaste,
                onTargetUpdated: onTargetUpdated
            )
        }

        var autoSent = false
        if options.autoSendAfterPaste && lockedTarget.permitsAutoSend {
            try sendReturnKey(for: lockedTarget)
            autoSent = true
        }
        return FinalInsertionMetrics(
            path: insertion.path,
            clipboardRestoreScheduled: insertion.clipboardRestoreScheduled,
            autoSent: autoSent
        )
    }

    func simulateKeyboardInsertion(_ text: String, into target: LockedTextTarget) throws {
        guard target.isUnchanged else { throw DictationRuntimeError.unsafePasteFallback }
        guard
            let source = CGEventSource(stateID: .hidSystemState)
                ?? CGEventSource(stateID: .combinedSessionState)
        else {
            throw DictationRuntimeError.focusedElementUnavailable
        }

        try postKeyboardTextChunks(
            Array(text.utf16),
            isTargetFocused: { target.isFocused },
            postChunk: { chunk, markTextAsPossiblyPosted in
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
                else {
                    throw DictationRuntimeError.focusedElementUnavailable
                }
                chunk.withUnsafeBufferPointer { buffer in
                    if let baseAddress = buffer.baseAddress {
                        down.keyboardSetUnicodeString(
                            stringLength: buffer.count, unicodeString: baseAddress)
                    }
                }
                down.post(tap: .cghidEventTap)
                markTextAsPossiblyPosted()

                guard let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                else {
                    throw DictationRuntimeError.focusedElementUnavailable
                }
                up.post(tap: .cghidEventTap)
            })
    }

    func postKeyboardTextChunks(
        _ unicodeValues: [UInt16],
        isTargetFocused: () -> Bool,
        postChunk: ([UInt16], () -> Void) throws -> Void
    ) throws {
        var mayHavePostedText = false
        let chunkSize = 48
        var chunkStart = 0
        while chunkStart < unicodeValues.count {
            guard isTargetFocused() else {
                let focusError = DictationRuntimeError.unsafePasteFallback
                if mayHavePostedText { throw PartialKeyboardInsertionError(underlying: focusError) }
                throw focusError
            }
            var chunkEnd = min(chunkStart + chunkSize, unicodeValues.count)
            if chunkEnd < unicodeValues.count, (0xD800...0xDBFF).contains(unicodeValues[chunkEnd - 1]) {
                chunkEnd -= 1
            }
            defer { chunkStart = chunkEnd }
            let chunk = Array(unicodeValues[chunkStart..<chunkEnd])
            do {
                try postChunk(chunk) {
                    mayHavePostedText = true
                }
            } catch {
                if mayHavePostedText {
                    throw PartialKeyboardInsertionError(underlying: error)
                }
                throw error
            }
        }
    }

    func mayAttemptPasteFallback(after error: Error) -> Bool {
        !(error is PartialKeyboardInsertionError)
    }

    func sendReturnKey(for target: LockedTextTarget) throws {
        guard target.isFocused else {
            throw DictationRuntimeError.unsafePasteFallback
        }
        guard
            let source = CGEventSource(stateID: .hidSystemState)
                ?? CGEventSource(stateID: .combinedSessionState)
        else {
            throw DictationRuntimeError.focusedElementUnavailable
        }

        let returnKey: CGKeyCode = CGKeyCode(kVK_Return)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false)
        else {
            throw DictationRuntimeError.focusedElementUnavailable
        }

        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    func isFocusedElement(_ target: AXUIElement, currentFocusedElement: AXUIElement?) -> Bool {
        guard let currentFocusedElement else { return false }
        return CFEqual(target, currentFocusedElement)
    }

    func copyTranscriptToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func sharedPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        var lhsIndex = lhs.startIndex
        var rhsIndex = rhs.startIndex
        var count = 0

        while lhsIndex < lhs.endIndex, rhsIndex < rhs.endIndex,
            lhs[lhsIndex] == rhs[rhsIndex]
        {
            count += 1
            lhs.formIndex(after: &lhsIndex)
            rhs.formIndex(after: &rhsIndex)
        }

        return count
    }
}

internal struct FinalTranscriptDeliveryService {
    nonisolated(nonsending) func deliverFinalText(
        _ finalText: String,
        currentOptions: DictationStartOptions?,
        activeStreamingTarget: LockedTextTarget?,
        sessionHadBoundTarget: Bool,
        isAccessibilityTrusted: () -> Bool,
        setWaitingForInsertionTarget: (Bool) -> Void,
        copyTranscriptToClipboard: (String) -> Void,
        insertFinalText: (String, LockedTextTarget, DictationStartOptions, Bool) throws
            -> FinalInsertionMetrics,
        replaceLiveText: (String, LockedTextTarget, DictationStartOptions, Bool) throws
            -> FinalInsertionMetrics,
        publishDiagnostic: (String) -> Void,
        publishFinalDeliveryMetrics: (FinalInsertionMetrics) -> Void
    ) async -> FinalTranscriptDeliveryOutcome {
        guard let currentOptions else {
            return .failed("Fehlende Diktat-Optionen.")
        }

        if currentOptions.finalResultDeliveryMode == .clipboardOnly {
            copyTranscriptToClipboard(finalText)
            publishDiagnostic("Finales Transkript wurde in die Zwischenablage kopiert.")
            setWaitingForInsertionTarget(false)
            return .copiedToClipboard
        }

        if !isAccessibilityTrusted() {
            if currentOptions.clipboardFallbackWhenNoTarget {
                copyTranscriptToClipboard(finalText)
                publishDiagnostic(
                    "Bedienungshilfen fehlen. Das finale Transkript wurde in die Zwischenablage kopiert und in der History gespeichert."
                )
                return .copiedToClipboard
            }

            publishDiagnostic(
                "Bedienungshilfen fehlen. Das finale Transkript bleibt in der History verfügbar.")
            return .historyOnlyNoTarget
        }

        if let activeStreamingTarget {
            do {
                let metrics: FinalInsertionMetrics
                if currentOptions.mode == .streaming {
                    metrics = try replaceLiveText(
                        finalText, activeStreamingTarget, currentOptions, true)
                } else {
                    metrics = try insertFinalText(
                        finalText, activeStreamingTarget, currentOptions, true)
                }
                publishFinalDeliveryMetrics(metrics)
                setWaitingForInsertionTarget(false)
                return .inserted
            } catch {
                publishDiagnostic(
                    "Das ursprüngliche Textziel ist nicht mehr verfügbar. Das finale Transkript bleibt in der History; ein anderes Textfeld wird nicht automatisch verwendet."
                )
                setWaitingForInsertionTarget(false)
                if currentOptions.clipboardFallbackWhenNoTarget {
                    copyTranscriptToClipboard(finalText)
                    publishDiagnostic(
                        "Das finale Transkript wurde in die Zwischenablage kopiert und in der History gespeichert.")
                    return .copiedToClipboard
                }
                return .historyOnlyNoTarget
            }
        }

        if sessionHadBoundTarget {
            setWaitingForInsertionTarget(false)
            if currentOptions.clipboardFallbackWhenNoTarget {
                copyTranscriptToClipboard(finalText)
                publishDiagnostic(
                    "Das ursprüngliche Textziel ist nicht mehr verfügbar. Das finale Transkript wurde in die Zwischenablage kopiert und in der History gespeichert.")
                return .copiedToClipboard
            }
            publishDiagnostic(
                "Das ursprüngliche Textziel ist nicht mehr verfügbar. Das finale Transkript bleibt in der History; ein anderes Textfeld wird nicht automatisch verwendet.")
            return .historyOnlyNoTarget
        }

        setWaitingForInsertionTarget(false)
        if currentOptions.clipboardFallbackWhenNoTarget {
            copyTranscriptToClipboard(finalText)
            publishDiagnostic(
                "Kein Textfeld gewählt. Das finale Transkript wurde in die Zwischenablage kopiert und in der History gespeichert."
            )
            return .copiedToClipboard
        }

        publishDiagnostic(
            "Kein Textfeld gewählt. Das finale Transkript bleibt in der History verfügbar.")
        return .historyOnlyNoTarget
    }
}
