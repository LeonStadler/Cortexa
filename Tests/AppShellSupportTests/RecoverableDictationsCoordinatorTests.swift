import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class RecoverableDictationsCoordinatorTests: XCTestCase {
    func testRefreshPublishesRecoveryLoadFailureWithoutClearingLastProjection() {
        let jobID = UUID()
        var loadError: Error?
        var shouldReturnSummary = true
        var diagnostics: [String] = []
        let coordinator = makeCoordinator(
            load: {
                if let loadError { throw loadError }
                return shouldReturnSummary ? [self.makeSummary(id: jobID)] : []
            },
            reprocess: { _ in },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: {},
            copy: { _ in },
            appendDiagnostic: { diagnostics.append($0) })

        coordinator.refresh()
        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
        XCTAssertNil(coordinator.recoverableDictationsLoadError)

        loadError = RecoveryTestError.loadFailed
        coordinator.refresh()

        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
        XCTAssertNotNil(coordinator.recoverableDictationsLoadError)
        XCTAssertEqual(diagnostics.count, 1)

        loadError = nil
        shouldReturnSummary = false
        coordinator.refresh()

        XCTAssertTrue(coordinator.recoverableDictations.isEmpty)
        XCTAssertNil(coordinator.recoverableDictationsLoadError)
    }

    func testReprocessCancellationRefreshesRecoveryAndClearsProgressProjection() async {
        let jobID = UUID()
        var diagnostics: [String] = []
        var loadCount = 0
        let coordinator = makeCoordinator(
            load: {
                loadCount += 1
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
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(diagnostics, ["Die Wiederverarbeitung wurde unterbrochen und kann erneut gestartet werden."])
    }

    func testSuccessfulReprocessRefreshesRecoveryAndHistoryBeforeClearingProgress() async {
        let jobID = UUID()
        var reprocessedIDs: [UUID] = []
        var loadCount = 0
        var historyReloadCount = 0
        let coordinator = makeCoordinator(
            load: {
                loadCount += 1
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
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(historyReloadCount, 1)
        XCTAssertNil(coordinator.reprocessingDictationID)
    }

    func testReprocessFailureRefreshesRecoveryAndClearsProgressProjection() async {
        let jobID = UUID()
        var diagnostics: [String] = []
        var loadCount = 0
        var historyReloadCount = 0
        let coordinator = makeCoordinator(
            load: {
                loadCount += 1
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

        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(historyReloadCount, 0)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertNil(coordinator.reprocessingDictationID)
    }

    func testDiscardFailureKeepsRecoveryEntryAndCopyUsesHistoryController() {
        let jobID = UUID()
        let entry = TranscriptHistoryEntry(
            id: jobID,
            text: "gesichertes Transkript",
            languageCode: "de-DE",
            mode: "finalize")
        var diagnostics: [String] = []
        var deleteFails = true
        var copiedEntry: TranscriptHistoryEntry?
        let coordinator = makeCoordinator(
            load: { [self.makeSummary(id: jobID)] },
            reprocess: { _ in },
            delete: { _ in
                if deleteFails { throw RecoveryTestError.deleteFailed }
            },
            currentHistory: { [entry] },
            reloadHistory: {},
            copy: { copiedEntry = $0 },
            appendDiagnostic: { diagnostics.append($0) })

        coordinator.refresh()
        coordinator.discard(jobID)
        XCTAssertEqual(coordinator.recoverableDictations.map(\.id), [jobID])
        XCTAssertEqual(diagnostics.count, 1)
        coordinator.copyTranscript(jobID)
        XCTAssertEqual(copiedEntry, entry)

        deleteFails = false
        coordinator.discard(jobID)
        XCTAssertTrue(coordinator.recoverableDictations.isEmpty)
    }

    private func makeCoordinator(
        load: @escaping () throws -> [RecoverableDictationSummary],
        reprocess: @escaping (UUID) async throws -> Void,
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
            failureMessage: nil)
    }
}

private enum RecoveryTestError: Error {
    case loadFailed
    case deleteFailed
    case reprocessFailed
}
