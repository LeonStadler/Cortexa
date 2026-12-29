import Foundation
import DictationOrchestrationCore
import XCTest
@testable import AppShellSupport

final class DictationLivePatchDeliveryCoordinatorTests: XCTestCase {
    func testDeliverInsertsResultFromCurrentGenerationAndTranscriptVersion() async {
        let trace = LivePatchDeliveryTrace()
        let result = makeResult(generation: 4, sequence: 12, text: "Aktueller Patch")
        let coordinator = makeCoordinator(
            insertionQueue: DictationTextInsertionQueue(label: "dictation.live-patch.accepted-test"),
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 4,
                transcriptVersion: LiveInsertionVersion(generation: 4, sequence: 12),
                isRunning: true,
                isStreaming: true),
            trace: trace)

        await coordinator.deliver(result)

        XCTAssertEqual(trace.insertedPatches, ["Aktueller Patch"])
    }

    func testDeliverSkipsStaleGenerationAndTranscriptVersion() async {
        let trace = LivePatchDeliveryTrace()
        let queue = DictationTextInsertionQueue(label: "dictation.live-patch.stale-test")
        let staleGenerationCoordinator = makeCoordinator(
            insertionQueue: queue,
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 5,
                transcriptVersion: LiveInsertionVersion(generation: 5, sequence: 12),
                isRunning: true,
                isStreaming: true),
            trace: trace)
        let staleVersionCoordinator = makeCoordinator(
            insertionQueue: queue,
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 4,
                transcriptVersion: LiveInsertionVersion(generation: 4, sequence: 11),
                isRunning: true,
                isStreaming: true),
            trace: trace)

        await staleGenerationCoordinator.deliver(
            makeResult(generation: 4, sequence: 12, text: "Alter Patch"))
        await staleVersionCoordinator.deliver(
            makeResult(generation: 4, sequence: 12, text: "Veraltete Version"))

        XCTAssertTrue(trace.insertedPatches.isEmpty)
    }

    func testDeliverSkipsInactiveAndNonStreamingSessions() async {
        let trace = LivePatchDeliveryTrace()
        let queue = DictationTextInsertionQueue(label: "dictation.live-patch.session-test")
        let inactiveCoordinator = makeCoordinator(
            insertionQueue: queue,
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 3,
                transcriptVersion: LiveInsertionVersion(generation: 3, sequence: 8),
                isRunning: false,
                isStreaming: true),
            trace: trace)
        let nonStreamingCoordinator = makeCoordinator(
            insertionQueue: queue,
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 3,
                transcriptVersion: LiveInsertionVersion(generation: 3, sequence: 8),
                isRunning: true,
                isStreaming: false),
            trace: trace)
        let result = makeResult(generation: 3, sequence: 8, text: "Nicht zustellen")

        await inactiveCoordinator.deliver(result)
        await nonStreamingCoordinator.deliver(result)

        XCTAssertTrue(trace.insertedPatches.isEmpty)
    }

    func testDeliverIgnoresEmptyPatch() async {
        let trace = LivePatchDeliveryTrace()
        let coordinator = makeCoordinator(
            insertionQueue: DictationTextInsertionQueue(label: "dictation.live-patch.empty-test"),
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 2,
                transcriptVersion: LiveInsertionVersion(generation: 2, sequence: 6),
                isRunning: true,
                isStreaming: true),
            trace: trace)

        await coordinator.deliver(makeResult(generation: 2, sequence: 6, text: ""))

        XCTAssertTrue(trace.insertedPatches.isEmpty)
    }

    func testDeliveryWaitsBehindEarlierWorkOnSharedInsertionQueue() async {
        let insertionQueue = DictationTextInsertionQueue(label: "dictation.live-patch.shared-queue-test")
        let trace = LivePatchDeliveryTrace()
        let queueEntered = expectation(description: "earlier insertion owns the queue")
        let releaseQueue = DispatchSemaphore(value: 0)
        insertionQueue.enqueue {
            queueEntered.fulfill()
            _ = releaseQueue.wait(timeout: .now() + 2)
            trace.append("earlier insertion")
        }
        await fulfillment(of: [queueEntered], timeout: 1)

        let coordinator = makeCoordinator(
            insertionQueue: insertionQueue,
            snapshot: DictationLivePatchAdmissionSnapshot(
                generation: 1,
                transcriptVersion: LiveInsertionVersion(generation: 1, sequence: 3),
                isRunning: true,
                isStreaming: true),
            trace: trace)
        let releaseTask = Task {
            try? await Task.sleep(for: .milliseconds(20))
            releaseQueue.signal()
        }

        await coordinator.deliver(makeResult(generation: 1, sequence: 3, text: "Patch"))
        await releaseTask.value

        XCTAssertEqual(trace.events, ["earlier insertion", "Patch"])
    }

    private func makeCoordinator(
        insertionQueue: DictationTextInsertionQueue,
        snapshot: DictationLivePatchAdmissionSnapshot,
        trace: LivePatchDeliveryTrace
    ) -> DictationLivePatchDeliveryCoordinator {
        DictationLivePatchDeliveryCoordinator(
            insertionQueue: insertionQueue,
            operations: DictationLivePatchDeliveryOperations(
                currentAdmissionSnapshot: { snapshot },
                insertPatch: { patch in
                    trace.recordPatch(patch)
                }))
    }

    private func makeResult(generation: UInt64, sequence: UInt64, text: String) -> LiveInsertionResult {
        LiveInsertionResult(generation: generation, sequence: sequence, text: text)
    }
}

private final class LivePatchDeliveryTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [String] = []
    private var storedPatches: [String] = []

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedEvents
    }

    var insertedPatches: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedPatches
    }

    func append(_ event: String) {
        lock.lock()
        storedEvents.append(event)
        lock.unlock()
    }

    func recordPatch(_ patch: String) {
        lock.lock()
        storedPatches.append(patch)
        storedEvents.append(patch)
        lock.unlock()
    }
}
