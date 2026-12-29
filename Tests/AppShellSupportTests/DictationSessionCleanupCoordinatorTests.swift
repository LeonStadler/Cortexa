import XCTest
@testable import AppShellSupport

@MainActor final class DictationSessionCleanupCoordinatorTests: XCTestCase {
    func testCleanupRunsOrderedResourceReleaseAndContinuesAfterCaptureStopError() async {
        let sessionID = UUID()
        let steps = CleanupSteps()
        let coordinator = makeCoordinator(
            steps: steps,
            captureStopError: true,
            resetGeneration: 4,
            drainStreaming: {})

        let didCleanup = await coordinator.cleanup(sessionID: sessionID)

        XCTAssertTrue(didCleanup)
        XCTAssertEqual(steps.snapshot(), [
            "claim",
            "debug-begin",
            "stop-capture",
            "diagnostic-capture-error",
            "wait-processing",
            "register-journal-finish",
            "reset-session",
            "end-ai-session",
            "reset-live-ai",
            "cancel-start-task",
            "cancel-pending-insertion",
            "invalidate-live-insertion",
            "cancel-drain-streaming-engine",
            "resume-playback",
            "reset-stabilizer",
            "publish-session-inactive",
            "schedule-runtime-unload",
            "release-cleanup",
            "debug-end"
        ])
    }

    func testCleanupReleasesAdmissionWhenSessionStateWasAlreadyReset() async {
        let steps = CleanupSteps()
        let coordinator = makeCoordinator(
            steps: steps,
            captureStopError: false,
            resetGeneration: nil,
            drainStreaming: {})

        let didCleanup = await coordinator.cleanup(sessionID: UUID())

        XCTAssertFalse(didCleanup)
        XCTAssertEqual(steps.snapshot(), [
            "claim",
            "debug-begin",
            "stop-capture",
            "wait-processing",
            "register-journal-finish",
            "reset-session",
            "end-ai-session",
            "release-cleanup"
        ])
    }

    func testCleanupDoesNothingWhenAdmissionIsRejected() async {
        let steps = CleanupSteps()
        let coordinator = makeCoordinator(
            steps: steps,
            captureStopError: false,
            resetGeneration: 1,
            claimGranted: false,
            drainStreaming: {})

        let didCleanup = await coordinator.cleanup(sessionID: UUID())

        XCTAssertFalse(didCleanup)
        XCTAssertEqual(steps.snapshot(), ["claim"])
    }

    func testCleanupWaitsForStreamingEngineDrainBeforeReleasingCleanup() async {
        let steps = CleanupSteps()
        let drainGate = CleanupDrainGate()
        let coordinator = makeCoordinator(
            steps: steps,
            captureStopError: false,
            resetGeneration: 4,
            drainStreaming: { await drainGate.suspend() })

        let cleanupTask = Task { await coordinator.cleanup(sessionID: UUID()) }
        await drainGate.waitUntilEntered()

        XCTAssertEqual(steps.snapshot().last, "cancel-drain-streaming-engine")
        XCTAssertFalse(steps.snapshot().contains("release-cleanup"))

        await drainGate.resume()
        let didCleanup = await cleanupTask.value

        XCTAssertTrue(didCleanup)
        XCTAssertLessThan(
            try XCTUnwrap(steps.snapshot().firstIndex(of: "cancel-drain-streaming-engine")),
            try XCTUnwrap(steps.snapshot().firstIndex(of: "release-cleanup")))
    }

    private func makeCoordinator(
        steps: CleanupSteps,
        captureStopError: Bool,
        resetGeneration: UInt64?,
        claimGranted: Bool = true,
        drainStreaming: @escaping () async -> Void
    ) -> DictationSessionCleanupCoordinator {
        DictationSessionCleanupCoordinator(
            operations: DictationSessionCleanupOperations(
                claimCleanup: { _ in steps.append("claim"); return claimGranted },
                publishDebug: { message in
                    steps.append(message.hasSuffix("begin") ? "debug-begin" : "debug-end")
                },
                stopAudioCapture: {
                    steps.append("stop-capture")
                    if captureStopError { throw CleanupTestError.captureStop }
                },
                waitForProcessingQueue: { steps.append("wait-processing") },
                registerJournalFinish: { _ in steps.append("register-journal-finish") },
                resetSessionState: { _ in steps.append("reset-session"); return resetGeneration },
                endAIProcessingSession: { _ in steps.append("end-ai-session") },
                resetLiveAIResilience: { steps.append("reset-live-ai") },
                cancelStartTask: { _ in steps.append("cancel-start-task") },
                cancelPendingStreamingInsertion: { steps.append("cancel-pending-insertion") },
                invalidateLiveInsertion: { _ in steps.append("invalidate-live-insertion") },
                cancelStreamingAndWait: { _ in
                    steps.append("cancel-drain-streaming-engine")
                    await drainStreaming()
                },
                resumePausedPlayback: { steps.append("resume-playback") },
                resetTranscriptStabilizer: { steps.append("reset-stabilizer") },
                publishSessionActivity: { _ in steps.append("publish-session-inactive") },
                scheduleRuntimeUnload: { steps.append("schedule-runtime-unload") },
                releaseCleanup: { _ in steps.append("release-cleanup") },
                publishDiagnostic: { _ in steps.append("diagnostic-capture-error") }))
    }
}

private actor CleanupDrainGate {
    private var hasEntered = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func suspend() async {
        hasEntered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilEntered() async {
        guard !hasEntered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func resume() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private final class CleanupSteps {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private enum CleanupTestError: Error {
    case captureStop
}
