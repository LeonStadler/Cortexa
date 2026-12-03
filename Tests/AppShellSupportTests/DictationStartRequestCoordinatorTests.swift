import AIProcessingCore
import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationStartRequestCoordinatorTests: XCTestCase {
    func testRejectedRequestDrainsUnloadBeforeAdmissionAndSkipsAcceptedStartOperations() async {
        let state = DictationStartRequestTestState()
        let coordinator = makeCoordinator(state: state, admission: .rejected("already running"))

        await coordinator.start(options: Self.startOptions())

        XCTAssertEqual(state.events, ["unload.drain", "admission", "diagnostic"])
    }

    func testAcceptedRequestRegistersStartTaskBeforeCancellingReprocessing() async throws {
        let state = DictationStartRequestTestState()
        let sessionID = UUID()
        let reprocessingTask: Task<Void, Error> = Task {
            try await Task.sleep(nanoseconds: 3_600_000_000_000)
        }
        let registrationEntered = expectation(description: "start task registration begins")
        state.registrationEntered = registrationEntered
        let coordinator = makeCoordinator(
            state: state,
            admission: .accepted(sessionID: sessionID, reprocessingTask: reprocessingTask))

        let startTask = Task {
            await coordinator.start(options: Self.startOptions())
        }
        await fulfillment(of: [registrationEntered], timeout: 1)

        XCTAssertEqual(
            state.events,
            ["unload.drain", "admission", "callbacks.invalidate", "start.register.begin"])
        XCTAssertFalse(reprocessingTask.isCancelled)

        state.completeRegistration()
        await startTask.value

        XCTAssertEqual(
            state.events,
            ["unload.drain", "admission", "callbacks.invalidate", "start.register.begin", "start.register.end", "reprocess.cancel"])
        XCTAssertTrue(reprocessingTask.isCancelled)
    }

    private func makeCoordinator(
        state: DictationStartRequestTestState,
        admission: DictationSessionStartAdmission
    ) -> DictationStartRequestCoordinator {
        DictationStartRequestCoordinator(
            operations: DictationStartRequestOperations(
                cancelPendingUnloadAndWait: { state.append("unload.drain") },
                admit: { _ in
                    state.append("admission")
                    return admission
                },
                publishDiagnostic: { _ in state.append("diagnostic") },
                invalidateASRCallbacks: { state.append("callbacks.invalidate") },
                registerStartTask: { _, _, _ in
                    await state.waitForRegistration()
                },
                cancelReprocessingTask: { task in
                    task?.cancel()
                    state.append("reprocess.cancel")
                }))
    }

    private static func startOptions() -> DictationStartOptions {
        DictationStartOptions(
            mode: .streaming,
            language: .english,
            translationOutput: .original,
            performance: .auto,
            selectedVoiceProviderID: "fermion.phonon2",
            selectedVoiceModelID: "fermion.phonon2",
            liveRewriteScope: .currentSentence,
            snippetRules: [],
            finalResultDeliveryMode: .insert,
            clipboardFallbackWhenNoTarget: false,
            simulateKeypresses: false,
            restoreClipboardAfterPaste: true,
            autoSendAfterPaste: false,
            muteMusicWhileDictating: false,
            asrInitialPrompt: nil,
            dictionaryTerms: [],
            liveContextText: nil,
            finalContextText: nil,
            aiProcessing: AIProcessingConfiguration(enabled: false, selectedModelID: nil),
            audioProcessing: AudioProcessingConfiguration(),
            soundFeedback: SoundFeedbackConfiguration(enabled: false, volume: 0))
    }
}

private final class DictationStartRequestTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [String] = []
    private var registrationContinuation: CheckedContinuation<Void, Never>?
    var registrationEntered: XCTestExpectation?

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedEvents
    }

    func append(_ event: String) {
        lock.lock()
        storedEvents.append(event)
        lock.unlock()
    }

    func waitForRegistration() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            registrationContinuation = continuation
            storedEvents.append("start.register.begin")
            let expectation = registrationEntered
            lock.unlock()
            expectation?.fulfill()
        }
        append("start.register.end")
    }

    func completeRegistration() {
        lock.lock()
        let continuation = registrationContinuation
        registrationContinuation = nil
        lock.unlock()
        continuation?.resume()
    }
}
