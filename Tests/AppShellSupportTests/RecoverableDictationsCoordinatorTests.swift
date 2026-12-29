import Combine
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

@MainActor
final class RecoverableDictationsCoordinatorTests: XCTestCase {
    func testRefreshPublishesRecoveryLoadFailureWithoutClearingLastProjection() async {
        let jobID = UUID()
        let load = RecoveryLoadState(result: .success([makeSummary(id: jobID)]))
        var diagnostics: [String] = []
        let coordinator = makeCoordinator(
            load: { try load.load() },
            reprocess: { _ in },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: {},
            copy: { _ in },
            appendDiagnostic: { diagnostics.append($0) })

        await coordinator.refresh()
        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
        XCTAssertNil(coordinator.recoverableDictationsLoadError)

        load.set(.failure(RecoveryTestError.loadFailed))
        await coordinator.refresh()

        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
        XCTAssertNotNil(coordinator.recoverableDictationsLoadError)
        XCTAssertEqual(diagnostics.count, 1)

        load.set(.success([]))
        await coordinator.refresh()

        XCTAssertTrue(coordinator.recoverableDictations.isEmpty)
        XCTAssertNil(coordinator.recoverableDictationsLoadError)
    }

    func testReprocessCancellationRefreshesRecoveryAndClearsProgressProjection() async {
        let jobID = UUID()
        var diagnostics: [String] = []
        let loadCount = RecoveryCallCounter()
        let coordinator = makeCoordinator(
            load: {
                loadCount.increment()
                return []
            },
            reprocess: { _ in throw CancellationError() },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: {},
            copy: { _ in },
            appendDiagnostic: { diagnostics.append($0) })
        let completion = watchForReprocessingFinish(coordinator)

        coordinator.reprocess(jobID)
        XCTAssertEqual(coordinator.reprocessingDictationID, jobID)
        coordinator.reprocess(UUID())
        XCTAssertEqual(coordinator.reprocessingDictationID, jobID)
        await fulfillment(of: [completion.expectation], timeout: 2)
        withExtendedLifetime(completion.observation) {}

        XCTAssertNil(coordinator.reprocessingDictationID)
        XCTAssertEqual(loadCount.value, 1)
        XCTAssertEqual(diagnostics, ["Die Wiederverarbeitung wurde unterbrochen und kann erneut gestartet werden."])
    }

    func testSuccessfulReprocessRefreshesRecoveryAndHistoryBeforeClearingProgress() async {
        let jobID = UUID()
        var reprocessedIDs: [UUID] = []
        let summaryCount = RecoveryCallCounter()
        var historyReloadCount = 0
        let coordinator = makeCoordinator(
            load: {
                summaryCount.increment()
                return []
            },
            reprocess: { reprocessedIDs.append($0) },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: { historyReloadCount += 1 },
            copy: { _ in },
            appendDiagnostic: { _ in })
        let completion = watchForReprocessingFinish(coordinator)

        coordinator.reprocess(jobID)
        XCTAssertEqual(coordinator.reprocessingDictationID, jobID)
        await fulfillment(of: [completion.expectation], timeout: 2)
        withExtendedLifetime(completion.observation) {}

        XCTAssertEqual(reprocessedIDs, [jobID])
        XCTAssertEqual(summaryCount.value, 1)
        XCTAssertEqual(historyReloadCount, 1)
        XCTAssertNil(coordinator.reprocessingDictationID)
    }

    func testReprocessFailureRefreshesRecoveryAndClearsProgressProjection() async {
        let jobID = UUID()
        var diagnostics: [String] = []
        let loadCount = RecoveryCallCounter()
        var historyReloadCount = 0
        let coordinator = makeCoordinator(
            load: {
                loadCount.increment()
                return []
            },
            reprocess: { _ in throw RecoveryTestError.reprocessFailed },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: { historyReloadCount += 1 },
            copy: { _ in },
            appendDiagnostic: { diagnostics.append($0) })
        let completion = watchForReprocessingFinish(coordinator)

        coordinator.reprocess(jobID)
        XCTAssertEqual(coordinator.reprocessingDictationID, jobID)
        await fulfillment(of: [completion.expectation], timeout: 2)
        withExtendedLifetime(completion.observation) {}

        XCTAssertEqual(loadCount.value, 1)
        XCTAssertEqual(historyReloadCount, 0)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertNil(coordinator.reprocessingDictationID)
    }

    func testDiscardFailureKeepsRecoveryEntryAndCopyUsesHistoryController() async {
        let jobID = UUID()
        let entry = TranscriptHistoryEntry(
            id: jobID,
            text: "gesichertes Transkript",
            languageCode: "de-DE",
            mode: "finalize")
        var diagnostics: [String] = []
        var deleteFails = true
        var copiedEntry: TranscriptHistoryEntry?
        let summary = makeSummary(id: jobID)
        let coordinator = makeCoordinator(
            load: { [summary] },
            reprocess: { _ in },
            delete: { _ in
                if deleteFails { throw RecoveryTestError.deleteFailed }
            },
            currentHistory: { [entry] },
            reloadHistory: {},
            copy: { copiedEntry = $0 },
            appendDiagnostic: { diagnostics.append($0) })

        await coordinator.refresh()
        coordinator.discard(jobID)
        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
        XCTAssertEqual(diagnostics.count, 1)
        coordinator.copyTranscript(jobID)
        XCTAssertEqual(copiedEntry, entry)

        deleteFails = false
        coordinator.discard(jobID)
        XCTAssertTrue(coordinator.recoverableDictations.isEmpty)
    }

    func testSlowRecoveryLoadDoesNotBlockMainActor() async {
        let jobID = UUID()
        let pause = RecoveryLoadPause()
        let summary = makeSummary(id: jobID)
        let coordinator = makeCoordinator(
            load: {
                pause.waitUntilReleased()
                return [summary]
            },
            reprocess: { _ in },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: {},
            copy: { _ in },
            appendDiagnostic: { _ in })

        let refresh = Task { await coordinator.refresh() }
        await pause.waitUntilStarted()
        var mainActorResponded = false
        await MainActor.run { mainActorResponded = true }
        XCTAssertTrue(mainActorResponded)
        pause.release()
        await refresh.value

        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
    }

    func testStalePageFailureDoesNotOverrideDeletion() async {
        let pause = RecoveryLoadPause()
        let coordinator = makeCoordinator(
            load: { [] }, reprocess: { _ in }, delete: { _ in },
            currentHistory: { [] }, reloadHistory: {}, copy: { _ in }, appendDiagnostic: { _ in })
        let page = Task { await coordinator.nextPage(browser: FailingRecoveryBrowser(pause: pause)) }
        await pause.waitUntilStarted()
        coordinator.applyDeletion([UUID()])
        pause.release()
        await page.value
        XCTAssertNil(coordinator.recoverableDictationsLoadError)
    }

    func testStaleRefreshCannotRestoreJobDiscardedWhileLoading() async {
        let jobID = UUID()
        let pause = RecoveryLoadPause()
        let summary = makeSummary(id: jobID)
        let coordinator = makeCoordinator(
            load: {
                pause.waitUntilReleased()
                return [summary]
            },
            reprocess: { _ in },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: {},
            copy: { _ in },
            appendDiagnostic: { _ in })

        let refresh = Task { await coordinator.refresh() }
        await pause.waitUntilStarted()
        coordinator.discard(jobID)
        pause.release()
        await refresh.value

        XCTAssertTrue(coordinator.recoverableDictations.isEmpty)
    }

    private func makeCoordinator(
        load: @escaping @Sendable () throws -> [RecoverableDictationSummary],
        reprocess: @escaping @MainActor @Sendable (UUID) async throws -> Void,
        delete: @escaping (UUID) throws -> Void,
        currentHistory: @escaping () -> [TranscriptHistoryEntry],
        reloadHistory: @escaping () -> Void,
        copy: @escaping (TranscriptHistoryEntry) -> Void,
        appendDiagnostic: @escaping (String) -> Void
    ) -> RecoverableDictationsCoordinator {
        RecoverableDictationsCoordinator(
            loadRecoverableDictations: load,
            reprocessDictation: reprocess,
            deleteDictation: delete,
            currentHistory: currentHistory,
            reloadHistory: reloadHistory,
            copyHistoryEntry: copy,
            appendDiagnostic: appendDiagnostic)
    }

    private func watchForReprocessingFinish(
        _ coordinator: RecoverableDictationsCoordinator
    ) -> (expectation: XCTestExpectation, observation: AnyCancellable) {
        let completion = expectation(description: "reprocessing finishes")
        let observation = coordinator.$reprocessingDictationID
            .dropFirst()
            .filter { $0 == nil }
            .sink { _ in completion.fulfill() }
        return (completion, observation)
    }

    private func makeSummary(id: UUID) -> RecoverableDictationSummary {
        RecoverableDictationSummary(
            id: id,
            createdAt: Date(timeIntervalSince1970: 1),
            state: .failed,
            modelID: "test-model",
            languageCode: "de-DE",
            confirmedSampleCount: 0,
            hasConfirmedAudio: false,
            canReprocessAudio: false,
            canResumeTextProcessing: false,
            canReprocessText: false,
            audioReprocessingUnavailableReason: nil,
            failureMessage: nil)
    }
}

private struct FailingRecoveryBrowser: HistoryBrowsing {
    let pause: RecoveryLoadPause
    func historyPage(limit: Int, offset: Int, search: String) throws -> [TranscriptHistoryEntry] { [] }
    func recoveryPage(limit: Int, offset: Int) throws -> [RecoverableDictationSummary] {
        pause.waitUntilReleased()
        throw RecoveryTestError.loadFailed
    }
    func revisions(jobID: UUID) throws -> [DictationResultRevision] { [] }
    func activate(jobID: UUID, revisionID: UUID) throws {}
    func retentionImpact(history: HistoryRetentionPolicy, audio: AudioRetentionPolicy, now: Date) throws -> RetentionImpact {
        RetentionImpact(expiredJobs: [], additionalAudioCount: 0)
    }
}

private enum RecoveryTestError: Error {
    case loadFailed
    case deleteFailed
    case reprocessFailed
}

private final class RecoveryLoadState: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<[RecoverableDictationSummary], Error>

    init(result: Result<[RecoverableDictationSummary], Error>) {
        self.result = result
    }

    func load() throws -> [RecoverableDictationSummary] {
        lock.lock()
        defer { lock.unlock() }
        return try result.get()
    }

    func set(_ result: Result<[RecoverableDictationSummary], Error>) {
        lock.lock()
        defer { lock.unlock() }
        self.result = result
    }
}

private final class RecoveryCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }
}

private final class RecoveryLoadPause: @unchecked Sendable {
    private let lock = NSLock()
    private let releaseGate = DispatchSemaphore(value: 0)
    private var hasStarted = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilReleased() {
        let waiters = withLock { () -> [CheckedContinuation<Void, Never>] in
            hasStarted = true
            let waiters = startedWaiters
            startedWaiters.removeAll()
            return waiters
        }
        waiters.forEach { $0.resume() }
        releaseGate.wait()
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let shouldResume = withLock { () -> Bool in
                guard !hasStarted else { return true }
                startedWaiters.append(continuation)
                return false
            }
            if shouldResume { continuation.resume() }
        }
    }

    func release() {
        releaseGate.signal()
    }

    private func withLock<Value>(_ operation: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}
