import Foundation

#if os(macOS)
import AppKit
// The SDK exposes the immutable AX prompt key as a mutable C global. Read it only on main.
@preconcurrency import ApplicationServices

private func runOnMainThread<T>(_ work: () throws -> T) throws -> T {
    if Thread.isMainThread {
        return try work()
    }

    return try DispatchQueue.main.sync(execute: work)
}

private enum AXFocusedElementProbe {
    case element(AXUIElement)
    case noFocusedElement(frontmostBundleIdentifier: String?)
    case apiDisabled(frontmostBundleIdentifier: String?)
    case probeFailed(frontmostBundleIdentifier: String?, reason: AXProbeFailureReason)
}

private enum AXAccessEvaluator {
    static func permissionSnapshot(promptIfNeeded: Bool = false) -> AccessibilityTrustSnapshot {
        let trusted = AXTextAccess.isTrusted(promptIfNeeded: promptIfNeeded)
        return AccessibilityTrustSnapshot(
            permissionState: trusted ? .granted : .denied,
            probeResult: focusedTextTargetProbe(),
            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    static func permissionState(promptIfNeeded: Bool = false) -> TextTargetPermissionState {
        permissionSnapshot(promptIfNeeded: promptIfNeeded).permissionState
    }

    static func probeFocusedTarget() -> (FocusedTextTargetProbeResult, TextTargetSnapshot?) {
        do {
            return try runOnMainThread {
                let probe = focusedElementProbe()
                switch probe {
                case .apiDisabled(let frontmostBundleIdentifier):
                    return (.apiDisabled(frontmostBundleIdentifier: frontmostBundleIdentifier), nil)
                case .noFocusedElement(let frontmostBundleIdentifier):
                    return (
                        .noFocusedElement(frontmostBundleIdentifier: frontmostBundleIdentifier), nil
                    )
                case .probeFailed(let frontmostBundleIdentifier, let reason):
                    return (
                        .probeFailed(
                            frontmostBundleIdentifier: frontmostBundleIdentifier,
                            reason: reason
                        ),
                        nil
                    )
                case .element(let element):
                    guard let binding = AXTextBinding.capture(element) else {
                        return (.unsupportedTarget(
                            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                            role: AXTextBinding.attribute(element, kAXRoleAttribute) as? String,
                            valueSettable: false), nil)
                    }
                    let snapshot = TextTargetSnapshot(
                        bindingID: UUID(),
                        capturedAt: Date(),
                        insertionRange: binding.selection,
                        capturedValue: binding.expectedValue,
                        fallbackBundleIdentifier: binding.fallbackBundleIdentifier,
                        element: element,
                        binding: binding)
                    return (.target, snapshot)
                }
            }
        } catch {
            return (
                .unableToReadValue(
                    frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?
                        .bundleIdentifier),
                nil
            )
        }
    }

    private static func focusedElementProbe() -> AXFocusedElementProbe {
        let systemWide = AXUIElementCreateSystemWide()
        let frontmostBundleIdentifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        var focused: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        )

        switch focusedResult {
        case .success:
            if let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
                return .element(focused as! AXUIElement)
            }
            return .noFocusedElement(frontmostBundleIdentifier: frontmostBundleIdentifier)
        case .apiDisabled:
            return .apiDisabled(frontmostBundleIdentifier: frontmostBundleIdentifier)
        case .noValue:
            return .noFocusedElement(frontmostBundleIdentifier: frontmostBundleIdentifier)
        case .cannotComplete:
            return .probeFailed(
                frontmostBundleIdentifier: frontmostBundleIdentifier,
                reason: .cannotComplete
            )
        case .failure:
            return .probeFailed(
                frontmostBundleIdentifier: frontmostBundleIdentifier,
                reason: .failure
            )
        default:
            return .probeFailed(
                frontmostBundleIdentifier: frontmostBundleIdentifier,
                reason: .unknown
            )
        }
    }

    private static func focusedTextTargetProbe() -> FocusedTextTargetProbeResult {
        switch focusedElementProbe() {
        case .element:
            return .target
        case .noFocusedElement(let frontmostBundleIdentifier):
            return .noFocusedElement(frontmostBundleIdentifier: frontmostBundleIdentifier)
        case .apiDisabled(let frontmostBundleIdentifier):
            return .apiDisabled(frontmostBundleIdentifier: frontmostBundleIdentifier)
        case .probeFailed(let frontmostBundleIdentifier, let reason):
            return .probeFailed(
                frontmostBundleIdentifier: frontmostBundleIdentifier,
                reason: reason
            )
        }
    }

}

public enum TextTargetError: Error, LocalizedError {
    case accessibilityDenied
    case unsupportedFocusedElement(role: String?)
    case focusedElementUnavailable
    case unableToReadValue
    case unableToWriteValue
    case unsafeClipboardFallback

    public var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            return "Accessibility permission is required."
        case .unsupportedFocusedElement(let role):
            if let role, !role.isEmpty {
                return "Focused element role \(role) is not a supported text input target."
            }
            return "Focused element is not a supported text input target."
        case .focusedElementUnavailable:
            return "No focused text input target is currently available."
        case .unableToReadValue:
            return "Failed to read focused text value."
        case .unableToWriteValue:
            return "Failed to write text value to the target element."
        case .unsafeClipboardFallback:
            return "Clipboard fallback was blocked because the original target app is no longer frontmost."
        }
    }
}

public enum AXTextAccess {
    public static func isTrusted(promptIfNeeded: Bool) -> Bool {
        guard promptIfNeeded else { return AXIsProcessTrusted() }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func permissionState(promptIfNeeded: Bool = false) -> TextTargetPermissionState {
        AXAccessEvaluator.permissionState(promptIfNeeded: promptIfNeeded)
    }

    public static func permissionSnapshot(promptIfNeeded: Bool = false) -> AccessibilityTrustSnapshot
    {
        AXAccessEvaluator.permissionSnapshot(promptIfNeeded: promptIfNeeded)
    }

    public static func probeFocusedTarget() -> FocusedTextTargetProbeResult {
        AXAccessEvaluator.probeFocusedTarget().0
    }
}

public final class AXTextTargetResolver: TextTargetResolver {
    public init() {}

    public func snapshotFocusedTarget() throws -> TextTargetSnapshot {
        let (probeResult, snapshot) = AXAccessEvaluator.probeFocusedTarget()
        switch probeResult {
        case .target:
            guard let snapshot else {
                throw TextTargetError.focusedElementUnavailable
            }
            return snapshot
        case .apiDisabled:
            throw TextTargetError.accessibilityDenied
        case .noFocusedElement:
            throw TextTargetError.focusedElementUnavailable
        case .unsupportedTarget(_, let role, _):
            throw TextTargetError.unsupportedFocusedElement(role: role)
        case .unableToReadValue:
            throw TextTargetError.unableToReadValue
        case .probeFailed:
            throw TextTargetError.accessibilityDenied
        }
    }
}

/// UTF-16 offsets are AX offsets. Reject invalid or split grapheme ranges, never clamp them.
public struct TextReplacement: Equatable, Sendable {
    public let value: String
    public let caret: NSRange

    public init?(value: String, range: NSRange, text: String) {
        guard range.location >= 0, range.length >= 0,
              range.location <= value.utf16.count, range.length <= value.utf16.count - range.location,
              let indices = Range(range, in: value),
              (indices.lowerBound == value.endIndex || value.indices.contains(indices.lowerBound)),
              (indices.upperBound == value.endIndex || value.indices.contains(indices.upperBound)) else { return nil }
        self.value = value.replacingCharacters(in: indices, with: text)
        caret = NSRange(location: range.location + text.utf16.count, length: 0)
    }
}

/// Keeps only a verified common prefix when preparing a streaming paste.
public struct StreamingTextReplacement: Equatable, Sendable {
    public let range: NSRange
    public let suffix: String

    public init?(value: String, insertedRange: NSRange, text: String, requestedPrefix: Int) {
        guard insertedRange.location >= 0, insertedRange.length >= 0,
              insertedRange.location <= value.utf16.count,
              insertedRange.length <= value.utf16.count - insertedRange.location,
              let oldRange = Range(insertedRange, in: value),
              (oldRange.lowerBound == value.endIndex || value.indices.contains(oldRange.lowerBound)),
              (oldRange.upperBound == value.endIndex || value.indices.contains(oldRange.upperBound)) else { return nil }
        let oldText = String(value[oldRange])
        var oldIndex = oldText.startIndex
        var newIndex = text.startIndex
        var count = 0
        while count < max(0, requestedPrefix), oldIndex < oldText.endIndex, newIndex < text.endIndex,
              String(oldText[oldIndex]).utf16.elementsEqual(String(text[newIndex]).utf16) {
            oldText.formIndex(after: &oldIndex)
            text.formIndex(after: &newIndex)
            count += 1
        }
        let prefixLength = oldText[..<oldIndex].utf16.count
        range = NSRange(location: insertedRange.location + prefixLength, length: insertedRange.length - prefixLength)
        suffix = String(text[newIndex...])
    }
}

/// Value snapshots are copied between queues. AX handles are immutable identities, used
/// synchronously only for capture and validation. No live target is encoded or persisted.
public struct AXTextBinding: @unchecked Sendable {
    public let element: AXUIElement
    public let insertionLocation: Int
    public let originalSelectedLength: Int
    public let fallbackBundleIdentifier: String?
    public let prefersKeyboardInsertion: Bool
    public var insertedLength: Int
    public private(set) var expectedValue = ""
    public private(set) var selection = NSRange()
    public var permitsAutoSend = true
    private var window: AXUIElement?
    private var pid: pid_t = 0

    public init(element: AXUIElement, insertionLocation: Int, originalSelectedLength: Int,
                fallbackBundleIdentifier: String?, prefersKeyboardInsertion: Bool, insertedLength: Int) {
        self.element = element
        self.insertionLocation = insertionLocation
        self.originalSelectedLength = originalSelectedLength
        self.fallbackBundleIdentifier = fallbackBundleIdentifier
        self.prefersKeyboardInsertion = prefersKeyboardInsertion
        self.insertedLength = insertedLength
    }

    fileprivate static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func selectedRange(_ element: AXUIElement) -> NSRange? {
        guard let value = attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func canWrite(_ element: AXUIElement, _ key: String) -> Bool {
        var writable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, key as CFString, &writable) == .success && writable.boolValue
    }

    private static func supportsInput(_ element: AXUIElement) -> Bool {
        guard let role = attribute(element, kAXRoleAttribute) as? String,
              [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role),
              attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              attribute(element, kAXEnabledAttribute) as? Bool != false else { return false }
        return canWrite(element, kAXValueAttribute) || canWrite(element, kAXSelectedTextAttribute)
            || attribute(element, "AXEditable") as? Bool == true
    }

    fileprivate static func capture(_ element: AXUIElement) -> Self? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSWorkspace.shared.frontmostApplication, pid == app.processIdentifier,
              supportsInput(element),
              let window = attribute(element, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
              let value = attribute(element, kAXValueAttribute) as? String,
              let range = selectedRange(element),
              range.location <= value.utf16.count, range.length <= value.utf16.count - range.location,
              Range(range, in: value) != nil else { return nil }
        var target = Self(
            element: element, insertionLocation: range.location, originalSelectedLength: range.length,
            fallbackBundleIdentifier: app.bundleIdentifier,
            prefersKeyboardInsertion: !canWrite(element, kAXValueAttribute), insertedLength: range.length)
        target.window = (window as! AXUIElement)
        target.pid = pid
        target.expectedValue = value
        target.selection = range
        return target.isFocused ? target : nil
    }

    public var isFocused: Bool {
        guard let window, pid > 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let current = Self.attribute(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
              CFEqual(current, element),
              let currentWindow = Self.attribute(element, kAXWindowAttribute), CFEqual(window, currentWindow)
        else { return false }
        return true
    }

    public var isUnchanged: Bool {
        guard isFocused, Self.supportsInput(element),
              let value = Self.attribute(element, kAXValueAttribute) as? String,
              value.utf16.elementsEqual(expectedValue.utf16),
              Self.selectedRange(element) == selection else { return false }
        return true
    }

    private func select(_ range: NSRange) throws {
        if Self.selectedRange(element) == range { return }
        var cfRange = CFRange(location: range.location, length: range.length)
        guard isFocused, let axRange = AXValueCreate(.cfRange, &cfRange),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange) == .success,
              Self.selectedRange(element) == range else { throw TextTargetError.unableToWriteValue }
    }

    public func replacing(_ text: String, allowPaste: Bool, restoreClipboard: Bool, preservingPrefixLength: Int) throws
        -> (target: Self, path: String, restoreScheduled: Bool) {
        let range = NSRange(location: insertionLocation, length: insertedLength)
        guard isFocused else { throw TextTargetError.focusedElementUnavailable }
        guard isUnchanged, let edit = TextReplacement(value: expectedValue, range: range, text: text)
        else { throw TextTargetError.unableToReadValue }
        var updated = self
        updated.selection = edit.caret
        updated.expectedValue = edit.value
        updated.insertedLength = text.utf16.count
        if !prefersKeyboardInsertion {
            guard isFocused else { throw TextTargetError.focusedElementUnavailable }
            let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, edit.value as CFString)
            if status == .success {
                try select(edit.caret)
                guard updated.isUnchanged else { throw TextTargetError.unableToWriteValue }
                return (updated, "axValueSet", false)
            }
            // Only definitive non-writes are safe to follow with a paste.
            guard status == .attributeUnsupported || status == .notImplemented else {
                throw TextTargetError.unableToWriteValue
            }
        }
        guard allowPaste, let patch = StreamingTextReplacement(
            value: expectedValue, insertedRange: range, text: text, requestedPrefix: preservingPrefixLength
        ) else { throw TextTargetError.unableToWriteValue }
        let restored = try paste(patch.suffix, range: patch.range, restoreClipboard: restoreClipboard)
        return (updated, "clipboardPaste", restored)
    }

    public func paste(_ text: String, range: NSRange, restoreClipboard: Bool) throws -> Bool {
        guard isUnchanged else { throw TextTargetError.unsafeClipboardFallback }
        try select(range)
        return try runOnMainThread {
            try MainActor.assumeIsolated {
                try ClipboardPasteRestorationCoordinator.shared.paste(text, restorePreviousContents: restoreClipboard) {
                    guard let source = CGEventSource(stateID: .combinedSessionState),
                          let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
                          let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false),
                          isFocused, Self.selectedRange(element) == range,
                          let current = Self.attribute(element, kAXValueAttribute) as? String,
                          current.utf16.elementsEqual(expectedValue.utf16)
                    else { throw TextTargetError.unsafeClipboardFallback }
                    down.flags = .maskCommand
                    up.flags = .maskCommand
                    down.postToPid(pid)
                    up.postToPid(pid)
                }
            }
        }
    }
}

public final class AXTextInserter: TextInserter {
    private let useClipboardFallback: Bool
    private let allowStreamingPaste: Bool
    private var active: (id: UUID, binding: AXTextBinding)?

    public init(useClipboardFallback: Bool = true, allowUnsafeStreamingClipboardFallback: Bool = false) {
        self.useClipboardFallback = useClipboardFallback
        allowStreamingPaste = useClipboardFallback && allowUnsafeStreamingClipboardFallback
    }

    public func insertFinalize(_ text: String, into target: TextTargetSnapshot) throws {
        try replace(text, into: target, allowPaste: useClipboardFallback)
        active = nil
    }

    public func applyStreamingPatch(committed: String, tail: String, into target: TextTargetSnapshot) throws {
        try replace(committed + tail, into: target, allowPaste: allowStreamingPaste)
    }

    private func replace(_ text: String, into target: TextTargetSnapshot, allowPaste: Bool) throws {
        try runOnMainThread {
            guard let binding = active?.id == target.bindingID ? active?.binding : target.binding
            else { throw TextTargetError.focusedElementUnavailable }
            let result = try binding.replacing(text, allowPaste: allowPaste, restoreClipboard: true, preservingPrefixLength: 0)
            active = (target.bindingID, result.target)
        }
    }
}

#else

public enum TextTargetError: Error {
    case unsupportedPlatform
}

public enum AXTextAccess {
    public static func permissionState(promptIfNeeded: Bool = false) -> TextTargetPermissionState {
        _ = promptIfNeeded
        return .denied
    }

    public static func permissionSnapshot(promptIfNeeded: Bool = false) -> AccessibilityTrustSnapshot
    {
        AccessibilityTrustSnapshot(
            permissionState: permissionState(promptIfNeeded: promptIfNeeded),
            probeResult: .apiDisabled(frontmostBundleIdentifier: nil),
            frontmostBundleIdentifier: nil
        )
    }

    public static func probeFocusedTarget() -> FocusedTextTargetProbeResult {
        .apiDisabled(frontmostBundleIdentifier: nil)
    }
}

public final class AXTextTargetResolver: TextTargetResolver {
    public init() {}

    public func snapshotFocusedTarget() throws -> TextTargetSnapshot {
        throw TextTargetError.unsupportedPlatform
    }
}

public final class AXTextInserter: TextInserter {
    public init(useClipboardFallback: Bool = true, allowUnsafeStreamingClipboardFallback: Bool = false) {
        _ = useClipboardFallback
        _ = allowUnsafeStreamingClipboardFallback
    }

    public func insertFinalize(_ text: String, into target: TextTargetSnapshot) throws {
        _ = text
        _ = target
        throw TextTargetError.unsupportedPlatform
    }

    public func applyStreamingPatch(committed: String, tail: String, into target: TextTargetSnapshot) throws {
        _ = committed
        _ = tail
        _ = target
        throw TextTargetError.unsupportedPlatform
    }
}

#endif
