#if canImport(XCTest)
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationSpeechRuntimeLifecycleCoordinatorTests: XCTestCase {
    func testUnpreparedRuntimeCancelsScheduledUnload() async {
        let state = SpeechRuntimeLifecycleTestState()
        state.timeoutIfPrepared = 0.05
        let unloaded = expectation(description: "cancelled unload is not attempted")
        unloaded.isInverted = true
        state.onUnload = { _ in unloaded.fulfill() }
        let coordinator = makeCoordinator(state: state)

        coordinator.scheduleUnloadIfNeeded()
        state.timeoutIfPrepared = nil
        coordinator.scheduleUnloadIfNeeded()

        await fulfillment(of: [unloaded], timeout: 0.1)

        XCTAssertEqual(state.unloadCount, 0)
    }

    func testActiveSessionDefersUnloadUntilSessionBecomesIdle() {
        let state = SpeechRuntimeLifecycleTestState()
        state.timeoutIfPrepared = 0.01
        state.admission = .sessionActive
        state.onAdmission = { count in
            if count == 1 {
                state.admission = .admitted
            }
        }
        let unloaded = expectation(description: "runtime unloads after the session becomes idle")
        state.onUnload = { _ in unloaded.fulfill() }
        let coordinator = makeCoordinator(state: state)

        coordinator.scheduleUnloadIfNeeded()

        wait(for: [unloaded], timeout: 2)

        XCTAssertEqual(state.admissionCount, 2)
        XCTAssertEqual(state.callbackRebindCount, 1)
        XCTAssertEqual(state.diagnostics, [
            "ASR runtime war im Leerlauf zu lange inaktiv und wird beim nächsten Start neu geladen."
        ])
        XCTAssertEqual(state.debugMessages.last, "runtime.unload.completed")
    }

    func testUnloadFailureIsReportedBeforeRetryAndCallbacksRebindOnlyAfterSuccess() {
        let state = SpeechRuntimeLifecycleTestState()
        state.timeoutIfPrepared = 0.01
        state.unloadErrorCount = 1
        let unloaded = expectation(description: "runtime unload retries successfully")
        state.onUnload = { count in
            if count == 2 {
                unloaded.fulfill()
            }
        }
        let coordinator = makeCoordinator(state: state)

        coordinator.scheduleUnloadIfNeeded()

        wait(for: [unloaded], timeout: 2)

        XCTAssertEqual(state.unloadCount, 2)
        XCTAssertEqual(state.callbackRebindCount, 1)
        XCTAssertEqual(state.diagnostics.count, 2)
        XCTAssertTrue(state.diagnostics[0].contains("ASR-Modell konnte nicht freigegeben werden"))
        XCTAssertEqual(
            state.diagnostics[1],
            "ASR runtime war im Leerlauf zu lange inaktiv und wird beim nächsten Start neu geladen.")
    }

    func testCancelAndWaitWaitsForInFlightRuntimeUnload() async {
        let state = SpeechRuntimeLifecycleTestState()
        state.timeoutIfPrepared = 0.01
        let unloadEntered = expectation(description: "unload has started")
        let cancellationFinished = expectation(description: "cancel waits for unload completion")
        let cancellationDidNotFinishEarly = expectation(description: "cancel remains pending")
        cancellationDidNotFinishEarly.isInverted = true
        let releaseUnload = DispatchSemaphore(value: 0)
        state.onUnload = { _ in
            unloadEntered.fulfill()
            _ = releaseUnload.wait(timeout: .now() + 2)
        }
        let coordinator = makeCoordinator(state: state)

        coordinator.scheduleUnloadIfNeeded()
        await fulfillment(of: [unloadEntered], timeout: 2)

        Task {
            await coordinator.cancelPendingUnloadAndWait()
            cancellationFinished.fulfill()
        }
        await fulfillment(of: [cancellationDidNotFinishEarly], timeout: 0.03)

        releaseUnload.signal()
        await fulfillment(of: [cancellationFinished], timeout: 2)
        XCTAssertEqual(state.callbackRebindCount, 1)
    }

    private func makeCoordinator(state: SpeechRuntimeLifecycleTestState)
        -> DictationSpeechRuntimeLifecycleCoordinator
    {
        DictationSpeechRuntimeLifecycleCoordinator(
            operations: DictationSpeechRuntimeLifecycleOperations(
                retentionTimeoutIfPrepared: { state.timeoutIfPrepared },
                unloadAdmission: {
                    let admission = state.admission
                    state.recordAdmission()
                    state.onAdmission?(state.admissionCount)
                    return admission
                },
                unloadRuntime: {
                    state.recordUnload()
                    state.onUnload?(state.unloadCount)
                    if state.consumeUnloadError() {
                        throw SpeechRuntimeLifecycleTestError.unloadFailed
                    }
                },
                rebindCallbacks: { state.recordCallbackRebind() },
                publishDiagnostic: { state.recordDiagnostic($0) },
                publishDebug: { state.recordDebug($0) }),
            sleep: { nanoseconds in try await Task.sleep(nanoseconds: nanoseconds) })
    }
}

private enum SpeechRuntimeLifecycleTestError: Error {
    case unloadFailed
}

private final class SpeechRuntimeLifecycleTestState: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var storedTimeoutIfPrepared: TimeInterval?
    private var storedAdmission: DictationSpeechRuntimeUnloadAdmission = .admitted
    private var storedAdmissionCount = 0
    private var storedUnloadCount = 0
    private var storedCallbackRebindCount = 0
    private var storedDiagnostics: [String] = []
    private var storedDebugMessages: [String] = []
    private var storedUnloadErrorCount = 0
    private var storedOnAdmission: ((Int) -> Void)?
    private var storedOnUnload: ((Int) -> Void)?

    var timeoutIfPrepared: TimeInterval? {
        get { lock.withLock { storedTimeoutIfPrepared } }
        set { lock.withLock { storedTimeoutIfPrepared = newValue } }
    }

    var admission: DictationSpeechRuntimeUnloadAdmission {
        get { lock.withLock { storedAdmission } }
        set { lock.withLock { storedAdmission = newValue } }
    }

    var admissionCount: Int { lock.withLock { storedAdmissionCount } }
    var unloadCount: Int { lock.withLock { storedUnloadCount } }
    var callbackRebindCount: Int { lock.withLock { storedCallbackRebindCount } }
    var diagnostics: [String] { lock.withLock { storedDiagnostics } }
    var debugMessages: [String] { lock.withLock { storedDebugMessages } }

    var unloadErrorCount: Int {
        get { lock.withLock { storedUnloadErrorCount } }
        set { lock.withLock { storedUnloadErrorCount = newValue } }
    }

    var onAdmission: ((Int) -> Void)? {
        get { lock.withLock { storedOnAdmission } }
        set { lock.withLock { storedOnAdmission = newValue } }
    }

    var onUnload: ((Int) -> Void)? {
        get { lock.withLock { storedOnUnload } }
        set { lock.withLock { storedOnUnload = newValue } }
    }

    func recordAdmission() {
        lock.withLock { storedAdmissionCount += 1 }
    }

    func recordUnload() {
        lock.withLock { storedUnloadCount += 1 }
    }

    func recordCallbackRebind() {
        lock.withLock { storedCallbackRebindCount += 1 }
    }

    func recordDiagnostic(_ value: String) {
        lock.withLock { storedDiagnostics.append(value) }
    }

    func recordDebug(_ value: String) {
        lock.withLock { storedDebugMessages.append(value) }
    }

    func consumeUnloadError() -> Bool {
        lock.withLock {
            guard storedUnloadErrorCount > 0 else { return false }
            storedUnloadErrorCount -= 1
            return true
        }
    }
}
#endif
