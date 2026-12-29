import Foundation

#if os(macOS)
import AppKit

/// Keeps clipboard based text insertion from blocking the main thread while
/// preserving the user's prior pasteboard contents when they remain unchanged.
@MainActor
public final class ClipboardPasteRestorationCoordinator {
    public static let shared = ClipboardPasteRestorationCoordinator()

    private struct PasteboardSnapshot {
        let items: [NSPasteboardItem]

        static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
            let items: [NSPasteboardItem] = pasteboard.pasteboardItems?.map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) {
                        copy.setData(data, forType: type)
                    }
                }
                return copy
            } ?? []
            return PasteboardSnapshot(items: items)
        }

        func restore(to pasteboard: NSPasteboard) {
            pasteboard.clearContents()
            guard !items.isEmpty else { return }
            pasteboard.writeObjects(items)
        }
    }

    private let restorationDelay: TimeInterval
    private var pendingSnapshot: PasteboardSnapshot?
    private var expectedChangeCount: Int?
    private var expectedPasteText: String?
    private var generation: UInt64 = 0

    public init(restorationDelay: TimeInterval = 0.05) {
        self.restorationDelay = restorationDelay
    }

    /// Writes and pastes text, then restores the captured clipboard after the
    /// target application has had time to consume it. All calls must run on the main actor.
    @discardableResult
    public func paste(
        _ text: String,
        to pasteboard: NSPasteboard = .general,
        restorePreviousContents: Bool,
        sendPaste: () throws -> Void
    ) throws -> Bool {
        if restorePreviousContents {
            if let expectedChangeCount,
               pasteboard.changeCount != expectedChangeCount
                || pasteboard.string(forType: .string) != expectedPasteText
            {
                pendingSnapshot = nil
                self.expectedChangeCount = nil
                expectedPasteText = nil
            }
            if pendingSnapshot == nil {
                pendingSnapshot = PasteboardSnapshot.capture(from: pasteboard)
            }
        } else {
            generation &+= 1
            pendingSnapshot = nil
            expectedChangeCount = nil
            expectedPasteText = nil
        }

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        expectedChangeCount = pasteboard.changeCount
        expectedPasteText = text

        do {
            try sendPaste()
        } catch {
            if restorePreviousContents {
                restorePendingSnapshot(to: pasteboard, expectedGeneration: nil)
            }
            throw error
        }

        guard restorePreviousContents else { return false }
        generation &+= 1
        let scheduledGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + restorationDelay) { [weak self] in
            guard let self else { return }
            self.restorePendingSnapshot(to: pasteboard, expectedGeneration: scheduledGeneration)
        }
        return true
    }

    private func restorePendingSnapshot(to pasteboard: NSPasteboard, expectedGeneration: UInt64?) {
        if let expectedGeneration, generation != expectedGeneration { return }
        guard let pendingSnapshot else { return }
        if let expectedChangeCount,
           pasteboard.changeCount == expectedChangeCount,
           pasteboard.string(forType: .string) == expectedPasteText
        {
            pendingSnapshot.restore(to: pasteboard)
        }
        self.pendingSnapshot = nil
        expectedChangeCount = nil
        expectedPasteText = nil
    }
}
#endif
