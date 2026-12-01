import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class RecoverableDictationsCoordinatorTests: XCTestCase {
    func testRefreshPublishesRecoveryLoadFailureWithoutClearingLastProjection() {
        let jobID = UUID()
        var current = [makeSummary(id: jobID)]
        var loadError: Error? = RecoveryTestError.loadFailed
        var projectedError: String?
        var diagnostics: [String] = []
        let coordinator = makeCoordinator(
            load: {
                if let loadError { throw loadError }
                return []
            },
            reprocess: { _ in },
            delete: { _ in },
            currentHistory: { [] },
            reloadHistory: {},
            copy: { _ in },
            currentReprocessingID: { nil },
            setRecoverable: { current = $0 },
            setLoadError: { projectedError = $0 },
            setReprocessingID: { _ in },
            removeRecoverable: { _ in },
            appendDiagnostic: { diagnostics.append($0) })

        coordinator.refresh()

        XCTAssertEqual(current.map(\.id), [jobID])
        XCTAssertNotNil(projectedError)
        XCTAssertEqual(diagnostics.count, 1)

        loadError = nil
        coordinator.refresh()

        XCTAssertTrue(current.isEmpty)
        XCTAssertNil(projectedError)
    }

    func testReprocessCancellationRefreshesRecoveryAndClearsProgressProjection() async {
        let jobID = UUID()
        let finished = expectation(description: "reprocessing cancellation finishes")
        var didStart = false
        var activeID: UUID?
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
            currentReprocessingID: { activeID },
            setRecoverable: { _ in },
            setLoadError: { _ in },
            setReprocessingID: { id in
                activeID = id
                if id == nil, didStart { finished.fulfill() }
                if id == jobID { didStart = true }
            },
            removeRecoverable: { _ in },
            appendDiagnostic: { diagnostics.append($0) })

        coordinator.reprocess(jobID)
        coordinator.reprocess(UUID())
        await fulfillment(of: [finished], timeout: 2)

        XCTAssertNil(activeID)
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(diagnostics, ["Die Wiederverarbeitung wurde unterbrochen und kann erneut gestartet werden."])
    }

    func testSuccessfulReprocessRefreshesRecoveryAndHistoryBeforeClearingProgress() async {
        let jobID = UUID()
        let finished = expectation(description: "successful reprocessing finishes")
        var didStart = false
        var activeID: UUID?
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
            currentReprocessingID: { activeID },
            setRecoverable: { _ in },
            setLoadError: { _ in },
            setReprocessingID: { id in
                activeID = id
                if id == nil, didStart { finished.fulfill() }
                if id == jobID { didStart = true }
            },
            removeRecoverable: { _ in },
            appendDiagnostic: { _ in })

        coordinator.reprocess(jobID)
        await fulfillment(of: [finished], timeout: 2)

        XCTAssertEqual(reprocessedIDs, [jobID])
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(historyReloadCount, 1)
        XCTAssertNil(activeID)
    }

    func testReprocessFailureRefreshesRecoveryAndClearsProgressProjection() async {
        let jobID = UUID()
        let finished = expectation(description: "reprocessing failure finishes")
        var didStart = false
        var activeID: UUID?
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
            currentReprocessingID: { activeID },
            setRecoverable: { _ in },
            setLoadError: { _ in },
            setReprocessingID: { id in
                activeID = id
                if id == nil, didStart { finished.fulfill() }
                if id == jobID { didStart = true }
            },
            removeRecoverable: { _ in },
            appendDiagnostic: { diagnostics.append($0) })

        coordinator.reprocess(jobID)
        await fulfillment(of: [finished], timeout: 2)

        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(historyReloadCount, 0)
        XCTAssertEqual(diagnostics.count, 1)
        XCTAssertNil(activeID)
    }

    func testDiscardFailureKeepsRecoveryEntryAndCopyUsesHistoryController() {
        let jobID = UUID()
        let entry = TranscriptHistoryEntry(
            id: jobID,
            text: "gesichertes Transkript",
            languageCode: "de-DE",
            mode: "finalize")
        var removedIDs: [UUID] = []
        var diagnostics: [String] = []
        var deleteFails = true
        var copiedEntry: TranscriptHistoryEntry?
        let coordinator = makeCoordinator(
            load: { [] },
            reprocess: { _ in },
            delete: { _ in
                if deleteFails { throw RecoveryTestError.deleteFailed }
            },
            currentHistory: { [entry] },
            reloadHistory: {},
            copy: { copiedEntry = $0 },
            currentReprocessingID: { nil },
            setRecoverable: { _ in },
            setLoadError: { _ in },
            setReprocessingID: { _ in },
            removeRecoverable: { removedIDs.append($0) },
            appendDiagnostic: { diagnostics.append($0) })

        coordinator.discard(jobID)
        XCTAssertTrue(removedIDs.isEmpty)
        XCTAssertEqual(diagnostics.count, 1)
        coordinator.copyTranscript(jobID)
        XCTAssertEqual(copiedEntry, entry)

        deleteFails = false
        coordinator.discard(jobID)
        XCTAssertEqual(removedIDs, [jobID])
    }

    private func makeCoordinator(
        load: @escaping () throws -> [RecoverableDictationSummary],
        reprocess: @escaping (UUID) async throws -> Void,
        delete: @escaping (UUID) throws -> Void,
        currentHistory: @escaping () -> [TranscriptHistoryEntry],
        reloadHistory: @escaping () -> Void,
        copy: @escaping (TranscriptHistoryEntry) -> Void,
        currentReprocessingID: @escaping () -> UUID?,
        setRecoverable: @escaping ([RecoverableDictationSummary]) -> Void,
        setLoadError: @escaping (String?) -> Void,
        setReprocessingID: @escaping (UUID?) -> Void,
        removeRecoverable: @escaping (UUID) -> Void,
        appendDiagnostic: @escaping (String) -> Void
    ) -> RecoverableDictationsCoordinator {
        RecoverableDictationsCoordinator(
            loadRecoverableDictations: load,
            reprocessDictation: reprocess,
            deleteDictation: delete,
            currentHistory: currentHistory,
            reloadHistory: reloadHistory,
            copyHistoryEntry: copy,
            currentReprocessingID: currentReprocessingID,
            setRecoverableDictations: setRecoverable,
            setLoadError: setLoadError,
            setReprocessingID: setReprocessingID,
            removeRecoverableDictation: removeRecoverable,
            appendDiagnostic: appendDiagnostic)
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
