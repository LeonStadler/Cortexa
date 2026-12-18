import ApplicationServices
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class DictationSessionTargetBindingCoordinatorTests: XCTestCase {
    func testManualBindingDoesNotReplaceExistingTarget() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let sessionID = UUID()
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: makeTarget(insertionLocation: 1))
        XCTAssertEqual(sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        XCTAssertEqual(sessionState.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: UUID())), .applied)
        XCTAssertEqual(sessionState.handle(.recordingStarted(sessionID: sessionID)), .applied)
        let coordinator = makeCoordinator(sessionLock: sessionLock, sessionState: sessionState, delivery: delivery)
        XCTAssertNil(coordinator.bindFirstTarget(makeTarget(insertionLocation: 2), sessionID: sessionID))
        XCTAssertEqual(delivery.state.target?.insertionLocation, 1)
    }
    func testAcceptedBindUpdatesDeliveryTargetAndPreservesSessionBindingID() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let sessionID = UUID()
        let existingBindingID = UUID()
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: makeTarget(insertionLocation: 1))
        XCTAssertEqual(sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        XCTAssertEqual(
            sessionState.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: existingBindingID)),
            .applied)
        let coordinator = makeCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            delivery: delivery)

        XCTAssertTrue(coordinator.bind(makeTarget(insertionLocation: 2), sessionID: sessionID))

        XCTAssertEqual(sessionState.snapshot().targetBindingID, existingBindingID)
        XCTAssertEqual(delivery.state.target?.insertionLocation, 2)
    }

    func testStaleSessionCannotMutateTargetOrSessionBinding() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let activeSessionID = UUID()
        let staleSessionID = UUID()
        let existingBindingID = UUID()
        let existingTarget = makeTarget(insertionLocation: 1)
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: existingTarget)
        XCTAssertEqual(
            sessionState.handle(.startRequested(sessionID: activeSessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(
            sessionState.handle(.targetAvailabilityChanged(
                sessionID: activeSessionID,
                bindingID: existingBindingID)),
            .applied)
        let coordinator = makeCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            delivery: delivery)

        XCTAssertFalse(coordinator.bind(makeTarget(insertionLocation: 2), sessionID: staleSessionID))
        XCTAssertFalse(coordinator.clear(sessionID: staleSessionID))

        XCTAssertEqual(sessionState.snapshot().targetBindingID, existingBindingID)
        XCTAssertEqual(sessionState.snapshot().state, .armingTarget)
        XCTAssertEqual(delivery.state.target?.insertionLocation, 1)
    }

    func testRejectedAvailabilityTransitionPreservesCurrentLiveTargetAndSessionBinding() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let sessionID = UUID()
        let existingBindingID = UUID()
        let existingTarget = makeTarget(insertionLocation: 1)
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: existingTarget)
        XCTAssertEqual(sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        XCTAssertEqual(
            sessionState.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: existingBindingID)),
            .applied)
        XCTAssertEqual(sessionState.handle(.recordingStarted(sessionID: sessionID)), .applied)
        XCTAssertEqual(sessionState.handle(.stopRequested(sessionID: sessionID)), .applied)
        let coordinator = makeCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            delivery: delivery)

        XCTAssertFalse(coordinator.bind(makeTarget(insertionLocation: 2), sessionID: sessionID))

        XCTAssertEqual(sessionState.snapshot().targetBindingID, existingBindingID)
        XCTAssertEqual(sessionState.snapshot().state, .finalizing)
        XCTAssertEqual(delivery.state.target?.insertionLocation, 1)
    }

    func testSuccessfulClearRemovesBindingAndWaitingForTargetRetryState() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let sessionID = UUID()
        let bindingID = UUID()
        let target = makeTarget(insertionLocation: 1)
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        delivery.begin(target: target)
        delivery.setWaitingForTarget(true)
        XCTAssertEqual(sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)), .applied)
        XCTAssertEqual(
            sessionState.handle(.targetAvailabilityChanged(sessionID: sessionID, bindingID: bindingID)),
            .applied)
        let coordinator = makeCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            delivery: delivery)

        XCTAssertTrue(coordinator.clear(sessionID: sessionID))

        XCTAssertNil(sessionState.snapshot().targetBindingID)
        XCTAssertNil(delivery.state.target)
        XCTAssertFalse(delivery.state.isWaitingForTarget)
    }

    func testAvailabilityUpdateSerializesBindingTransitionWithSessionOwner() {
        let sessionLock = NSLock()
        let sessionState = DictationSessionOwner()
        let sessionID = UUID()
        let delivery = LiveTextDeliveryCoordinator(insertionService: StreamingTextInsertionService())
        XCTAssertEqual(
            sessionState.handle(.startRequested(sessionID: sessionID, mode: .streamingInsert)),
            .applied)
        XCTAssertEqual(sessionState.handle(.recordingStarted(sessionID: sessionID)), .applied)
        let coordinator = makeCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            delivery: delivery)

        coordinator.updateAvailability(makeTarget(insertionLocation: 1))

        let firstBindingID = sessionState.snapshot().targetBindingID
        XCTAssertNotNil(firstBindingID)

        coordinator.updateAvailability(makeTarget(insertionLocation: 2))
        XCTAssertEqual(sessionState.snapshot().targetBindingID, firstBindingID)

        coordinator.updateAvailability(nil)
        XCTAssertNil(sessionState.snapshot().targetBindingID)
    }

    private func makeCoordinator(
        sessionLock: NSLock,
        sessionState: DictationSessionOwner,
        delivery: LiveTextDeliveryCoordinator
    ) -> DictationSessionTargetBindingCoordinator {
        DictationSessionTargetBindingCoordinator(
            sessionLock: sessionLock,
            sessionState: sessionState,
            liveTextDeliveryCoordinator: delivery)
    }

    private func makeTarget(insertionLocation: Int) -> LockedTextTarget {
        LockedTextTarget(
            element: AXUIElementCreateSystemWide(),
            insertionLocation: insertionLocation,
            originalSelectedLength: 0,
            fallbackBundleIdentifier: "com.example.editor",
            prefersKeyboardInsertion: false,
            insertedLength: 0)
    }
}
