import Foundation
import XCTest
@testable import AppShellSupport

final class SpeechRuntimeRetentionCoordinatorTests: XCTestCase {
    func testTimeoutAttemptsUnloadOnce() {
        let coordinator = makeCoordinator()
        let attempted = expectation(description: "retention timeout attempts unload")
        let calls = LockedCallCounter()

        coordinator.schedule(
            after: 0.02,
            attempt: {
                calls.increment()
                attempted.fulfill()
                return .unloaded
            },
            onRetry: { _ in XCTFail("Unexpected retry") },
            onScheduled: { _ in })

        wait(for: [attempted], timeout: 2)
        XCTAssertEqual(calls.value, 1)
    }

    func testCancellationPreventsPendingUnload() {
        let coordinator = makeCoordinator()
        let attempted = expectation(description: "cancelled timeout does not unload")
        attempted.isInverted = true

        coordinator.schedule(
            after: 0.05,
            attempt: {
                attempted.fulfill()
                return .unloaded
            },
            onRetry: { _ in XCTFail("Unexpected retry") },
            onScheduled: { _ in })
        coordinator.cancel()

        wait(for: [attempted], timeout: 0.15)
    }

    func testDeferredUnloadRetriesUntilRuntimeIsIdle() {
        let coordinator = makeCoordinator()
        let unloaded = expectation(description: "deferred unload eventually succeeds")
        let calls = LockedCallCounter()

        coordinator.schedule(
            after: 0.015,
            attempt: {
                calls.increment()
                if calls.value == 1 { return .deferUntilIdle }
                unloaded.fulfill()
                return .unloaded
            },
            onRetry: { _ in XCTFail("Unexpected retry") },
            onScheduled: { _ in })

        wait(for: [unloaded], timeout: 2)
        XCTAssertEqual(calls.value, 2)
    }

    func testNewScheduleInvalidatesPreviousTimer() {
        let coordinator = makeCoordinator()
        let currentAttempted = expectation(description: "new timer attempts unload")
        let staleAttempted = expectation(description: "old timer stays cancelled")
        staleAttempted.isInverted = true

        coordinator.schedule(
            after: 0.06,
            attempt: {
                staleAttempted.fulfill()
                return .unloaded
            },
            onRetry: { _ in XCTFail("Unexpected retry") },
            onScheduled: { _ in })
        coordinator.schedule(
            after: 0.02,
            attempt: {
                currentAttempted.fulfill()
                return .unloaded
            },
            onRetry: { _ in XCTFail("Unexpected retry") },
            onScheduled: { _ in })

        wait(for: [currentAttempted, staleAttempted], timeout: 0.2)
    }

    func testUnloadFailureIsReportedAndRetried() {
        let coordinator = makeCoordinator()
        let retried = expectation(description: "failed unload is retried")
        let calls = LockedCallCounter()
        let diagnostics = LockedCallCounter()

        coordinator.schedule(
            after: 0.015,
            attempt: {
                calls.increment()
                if calls.value == 1 { return .retry("temporary unload failure") }
                retried.fulfill()
                return .unloaded
            },
            onRetry: { message in
                XCTAssertEqual(message, "temporary unload failure")
                diagnostics.increment()
            },
            onScheduled: { _ in })

        wait(for: [retried], timeout: 2)
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(diagnostics.value, 1)
    }

    func testCancellationCanAwaitAnInFlightUnloadWithoutBlockingItsCaller() async {
        let coordinator = makeCoordinator()
        let attemptEntered = expectation(description: "unload attempt entered")
        let cancellationDidNotFinishEarly = expectation(description: "cancellation waits for the attempt")
        cancellationDidNotFinishEarly.isInverted = true
        let cancellationFinished = expectation(description: "cancellation resumes after the attempt")
        let releaseAttempt = DispatchSemaphore(value: 0)

        coordinator.schedule(
            after: 0.015,
            attempt: {
                attemptEntered.fulfill()
                _ = releaseAttempt.wait(timeout: .now() + 2)
                return .unloaded
            },
            onRetry: { _ in XCTFail("Unexpected retry") },
            onScheduled: { _ in })

        await fulfillment(of: [attemptEntered], timeout: 2)
        Task {
            await coordinator.cancelAndWait()
            cancellationFinished.fulfill()
        }
        await fulfillment(of: [cancellationDidNotFinishEarly], timeout: 0.03)

        releaseAttempt.signal()
        await fulfillment(of: [cancellationFinished], timeout: 2)
    }

    private func makeCoordinator() -> SpeechRuntimeRetentionCoordinator {
        SpeechRuntimeRetentionCoordinator(
            sleep: { nanoseconds in try await Task.sleep(nanoseconds: nanoseconds) })
    }
}

private final class LockedCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
