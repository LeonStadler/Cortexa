import ApplicationServices
import XCTest
@testable import AppShellSupport

@MainActor
final class LiveTextDeliveryCoordinatorTests: XCTestCase {
    func testManualTargetDisablesAutoSendAndReturnsPendingPreview() {
        let coordinator = makeCoordinator()
        coordinator.begin(target: nil)
        coordinator.disableAutomaticTargetAcquisition()
        coordinator.insertLivePatch(
            "Zwischentext",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(resolve: { nil }, insert: { _, _, _, _ in
                XCTFail("No target is bound")
                return self.makeTarget()
            }))

        let pending = coordinator.bindManualTarget(makeTarget())
        XCTAssertEqual(pending, "Zwischentext")
        XCTAssertEqual(coordinator.state.target?.permitsAutoSend, false)
        XCTAssertTrue(coordinator.state.sessionHadBoundTarget)
    }
    func testDisabledAutomaticTargetAcquisitionRetainsPreviewWithoutResolving() {
        let coordinator = makeCoordinator()
        coordinator.begin(target: nil)
        coordinator.disableAutomaticTargetAcquisition()
        coordinator.insertLivePatch(
            "gesprochener Text",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(
                resolve: { XCTFail("Automatic target resolution is disabled"); return nil },
                insert: { _, _, _, _ in XCTFail("No target is bound"); return self.makeTarget() }))
        XCTAssertNil(coordinator.state.target)
        XCTAssertFalse(coordinator.state.isWaitingForTarget)
        XCTAssertEqual(coordinator.state.latestPreview, "gesprochener Text")
    }
    func testMissingTargetRetainsLatestPreviewAndSchedulesRetry() {
        let coordinator = makeCoordinator()
        coordinator.begin(target: nil)
        var published: [String] = []
        var retryCount = 0

        coordinator.insertLivePatch(
            "gesprochener Text",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(
                resolve: { nil },
                insert: { _, _, _, _ in XCTFail("No target is available"); return self.makeTarget() },
                publishTranscript: { published.append($0) },
                scheduleRetry: { retryCount += 1 }
            ))

        XCTAssertEqual(coordinator.state.latestPreview, "gesprochener Text")
        XCTAssertTrue(coordinator.state.isWaitingForTarget)
        XCTAssertNil(coordinator.state.target)
        XCTAssertEqual(published, ["gesprochener Text"])
        XCTAssertEqual(retryCount, 1)
    }

    func testLivePatchUsesExistingTargetAndPreservedPrefix() {
        let coordinator = makeCoordinator()
        var target = makeTarget(insertedLength: 11)
        coordinator.begin(target: target)
        coordinator.insertLivePatch(
            "hello world",
            maximumMutableCharacterCount: 5,
            operations: makeOperations(
                resolve: { XCTFail("Existing target should be used"); return nil },
                insert: { text, receivedTarget, allowFallbackPaste, preservedPrefix in
                    XCTAssertEqual(text, "hello world")
                    XCTAssertTrue(CFEqual(receivedTarget.element, target.element))
                    XCTAssertFalse(allowFallbackPaste)
                    XCTAssertEqual(preservedPrefix, 0)
                    var insertedTarget = receivedTarget
                    insertedTarget.insertedLength = text.count
                    return insertedTarget
                }
            ))

        XCTAssertEqual(coordinator.state.latestPreview, "hello world")
        XCTAssertFalse(coordinator.state.isWaitingForTarget)
        XCTAssertEqual(coordinator.state.target?.insertedLength, 11)

        target.insertedLength = 11
        coordinator.insertLivePatch(
            "hello brave world",
            maximumMutableCharacterCount: 5,
            operations: makeOperations(
                resolve: { nil },
                insert: { _, _, _, preservedPrefix in
                    XCTAssertEqual(preservedPrefix, 6)
                    return self.makeTarget(insertedLength: 17)
                }
            ))

        XCTAssertEqual(coordinator.state.latestPreview, "hello brave world")
        XCTAssertEqual(coordinator.state.target?.insertedLength, 17)
    }

    func testFailedInsertionOnBoundTargetNeverRebindsToCurrentFocus() {
        let coordinator = makeCoordinator()
        let originalTarget = makeTarget()
        let reboundTarget = makeTarget()
        coordinator.begin(target: originalTarget)
        var insertCount = 0
        var availability: [LockedTextTarget?] = []

        coordinator.insertLivePatch(
            "finaler Live-Text",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(
                resolve: { XCTFail("A lost bound target must never be rebound"); return reboundTarget },
                insert: { _, receivedTarget, _, _ in
                    insertCount += 1
                    throw DictationRuntimeError.focusedElementUnavailable
                },
                updateTargetAvailability: { availability.append($0) }
            ))

        XCTAssertEqual(insertCount, 1)
        XCTAssertEqual(availability.count, 2)
        XCTAssertNil(availability[0])
        XCTAssertNil(availability[1])
        XCTAssertNil(coordinator.state.target)
        XCTAssertFalse(coordinator.state.isWaitingForTarget)
        XCTAssertEqual(coordinator.state.latestPreview, "finaler Live-Text")
        XCTAssertTrue(coordinator.state.sessionHadBoundTarget)
    }

    func testLostBoundTargetRetainsPreviewWithoutSchedulingAutomaticRetry() {
        let coordinator = makeCoordinator()
        coordinator.begin(target: makeTarget())
        var insertCount = 0
        var retryCount = 0
        var diagnostics: [String] = []

        coordinator.insertLivePatch(
            "Text bleibt erhalten",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(
                resolve: { XCTFail("A lost bound target must not be resolved again"); return self.makeTarget() },
                insert: { _, _, _, _ in
                    insertCount += 1
                    throw DictationRuntimeError.unsafePasteFallback
                },
                scheduleRetry: { retryCount += 1 },
                publishDiagnostic: { diagnostics.append($0) }
            ))

        XCTAssertEqual(insertCount, 1)
        XCTAssertNil(coordinator.state.target)
        XCTAssertFalse(coordinator.state.isWaitingForTarget)
        XCTAssertEqual(coordinator.state.latestPreview, "Text bleibt erhalten")
        XCTAssertEqual(retryCount, 0)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertTrue(diagnostics[0].contains("ursprüngliche Textfeld"))
    }

    func testRetryInsertsLatestPreviewAndClearsWaitingState() {
        let coordinator = makeCoordinator()
        coordinator.begin(target: nil)
        let expectedTarget = makeTarget()
        coordinator.insertLivePatch(
            "gespeicherte Vorschau",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(resolve: { nil }, insert: { _, _, _, _ in self.makeTarget() }))

        var diagnostic: String?
        coordinator.retryPendingInsertion(
            operations: makeOperations(
                resolve: { expectedTarget },
                insert: { text, receivedTarget, allowFallbackPaste, preservedPrefix in
                    XCTAssertEqual(text, "gespeicherte Vorschau")
                    XCTAssertTrue(CFEqual(receivedTarget.element, expectedTarget.element))
                    XCTAssertTrue(allowFallbackPaste)
                    XCTAssertEqual(preservedPrefix, 0)
                    return receivedTarget
                },
                publishDiagnostic: { diagnostic = $0 }
            ))

        XCTAssertFalse(coordinator.state.isWaitingForTarget)
        XCTAssertTrue(CFEqual(coordinator.state.target?.element, expectedTarget.element))
        XCTAssertEqual(coordinator.state.latestPreview, "gespeicherte Vorschau")
        XCTAssertEqual(diagnostic, "Textziel erkannt. Der aktuelle Streaming-Text wird jetzt eingefügt.")
    }

    func testNonRecoverableRebindFailureRequestsSessionAbort() {
        let coordinator = makeCoordinator()
        coordinator.begin(target: makeTarget())
        var abortReason: String?

        coordinator.insertLivePatch(
            "preview",
            maximumMutableCharacterCount: 72,
            operations: makeOperations(
                resolve: { self.makeTarget() },
                insert: { _, _, _, _ in throw DictationRuntimeError.accessibilityPermissionDenied },
                abortSession: { abortReason = $0 }
            ))

        XCTAssertEqual(abortReason, "Streaming insert failed: Bedienungshilfen-Berechtigung fehlt.")
    }

    private func makeOperations(
        resolve: @escaping () -> LockedTextTarget?,
        insert: @escaping (String, LockedTextTarget, Bool, Int) throws -> LockedTextTarget,
        updateTargetAvailability: @escaping (LockedTextTarget?) -> Void = { _ in },
        publishTranscript: @escaping (String) -> Void = { _ in },
        scheduleRetry: @escaping () -> Void = {},
        publishDiagnostic: @escaping (String) -> Void = { _ in },
        abortSession: @escaping (String) -> Void = { _ in }
    ) -> LiveTextDeliveryOperations {
        LiveTextDeliveryOperations(
            resolveAvailableTarget: resolve,
            insertText: insert,
            updateTargetAvailability: updateTargetAvailability,
            publishTranscript: publishTranscript,
            scheduleRetry: scheduleRetry,
            publishDiagnostic: publishDiagnostic,
            abortSession: abortSession)
    }

    private func makeTarget() -> LockedTextTarget {
        makeTarget(insertedLength: 0)
    }

    private func makeTarget(insertedLength: Int) -> LockedTextTarget {
        LockedTextTarget(
            element: AXUIElementCreateSystemWide(),
            insertionLocation: 0,
            originalSelectedLength: 0,
            fallbackBundleIdentifier: "com.example.editor",
            prefersKeyboardInsertion: false,
            insertedLength: insertedLength)
    }

    private func makeCoordinator() -> LiveTextDeliveryCoordinator {
        LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
    }
}
