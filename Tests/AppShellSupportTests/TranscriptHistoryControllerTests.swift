#if canImport(XCTest)
import AppKit
import Foundation
import JobPersistence
import SQLite3
import XCTest
@testable import AppShellSupport

@MainActor
final class TranscriptHistoryControllerTests: XCTestCase {
    func testHistoryEntryWithoutDeliveryFieldsDecodesAsUnknown() throws {
        let entry = TranscriptHistoryEntry(
            id: UUID(), text: "legacy entry", languageCode: "de", mode: "finalize")
        let encoded = try JSONEncoder().encode(entry)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "deliveryStatus")
        object.removeValue(forKey: "deliveryFailureDetail")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(TranscriptHistoryEntry.self, from: legacyData)

        XCTAssertEqual(decoded.deliveryStatus, .unknown)
        XCTAssertNil(decoded.deliveryFailureDetail)
        XCTAssertEqual(decoded.text, "legacy entry")
    }

    func testLoadHistoryPrunesExpiredEntriesAfterLegacyImport() async {
        let oldEntry = TranscriptHistoryEntry(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            createdAt: Date().addingTimeInterval(-10 * 24 * 60 * 60),
            text: "old",
            languageCode: "de",
            mode: "finalize"
        )
        let freshEntry = TranscriptHistoryEntry(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            createdAt: Date(),
            text: "fresh",
            languageCode: "de",
            mode: "streaming"
        )

        let store = AppShellTestHistoryStore(loadResult: [oldEntry, freshEntry])
        let initialHistory: [TranscriptHistoryEntry] = []
        let retentionPolicy: HistoryRetentionPolicy = .sevenDays
        var diagnostics: [String] = []
        var audits: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            currentHistoryRetentionPolicy: { retentionPolicy },
            loadPersistentHistory: { [oldEntry, freshEntry] },
            appendDiagnostic: { diagnostics.append($0) },
            appendAudit: { audits.append($0) }
        )

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [freshEntry])
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 1)
        XCTAssertTrue(diagnostics.contains("History geladen: 1"))
        XCTAssertTrue(audits.isEmpty)
    }

    func testLoadHistoryClearsStateWhenLoadingFails() async {
        let store = AppShellTestHistoryStore(loadResult: [])
        store.loadError = AppShellTestHistoryStoreError.loadFailed

        let initialHistory: [TranscriptHistoryEntry] = [
            TranscriptHistoryEntry(text: "stale", languageCode: "de", mode: "finalize")
        ]
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            appendDiagnostic: { diagnostics.append($0) }
        )

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [])
        XCTAssertTrue(diagnostics.first?.hasPrefix("History-Load fehlgeschlagen:") == true)
    }

    func testPersistentHistoryRemainsAvailableWhenLegacyLoadFails() async {
        let store = AppShellTestHistoryStore(loadResult: [])
        store.loadError = AppShellTestHistoryStoreError.loadFailed
        let saved = TranscriptHistoryEntry(text: "SQLite result", languageCode: "de", mode: "finalize")
        let initialHistory: [TranscriptHistoryEntry] = []
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            loadPersistentHistory: { [saved] },
            appendDiagnostic: { diagnostics.append($0) })

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [saved])
        XCTAssertTrue(diagnostics.contains { $0.hasPrefix("History-Load fehlgeschlagen:") })
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 0)
    }

    func testLegacyEntriesRemainAvailableWhenBothImportAndPersistentReadFail() async {
        let legacy = TranscriptHistoryEntry(text: "Legacy", languageCode: "de", mode: "finalize")
        let store = AppShellTestHistoryStore(loadResult: [legacy])
        let initialHistory: [TranscriptHistoryEntry] = []
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            loadPersistentHistory: { throw AppShellTestHistoryStoreError.loadFailed },
            importLegacyHistory: { _ in throw AppShellTestHistoryStoreError.importFailed },
            appendDiagnostic: { diagnostics.append($0) })

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [legacy])
        XCTAssertTrue(diagnostics.contains { $0.hasPrefix("Gespeicherte History konnte ebenfalls nicht geladen werden:") })
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 0)
    }

    func testLoadHistoryKeepsReadableLegacyEntriesWhenImportFails() async {
        let legacyEntry = TranscriptHistoryEntry(text: "still available", languageCode: "de", mode: "finalize")
        let store = AppShellTestHistoryStore(loadResult: [legacyEntry])
        let initialHistory: [TranscriptHistoryEntry] = []
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            importLegacyHistory: { _ in throw AppShellTestHistoryStoreError.importFailed },
            appendDiagnostic: { diagnostics.append($0) }
        )

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [legacyEntry])
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 0)
        XCTAssertTrue(diagnostics.first?.hasPrefix("History-Load fehlgeschlagen:") == true)
    }

    func testLegacyHistoryCanBeRetriedWhenRetirementFailsAfterImport() async {
        let legacyEntry = TranscriptHistoryEntry(text: "imported once", languageCode: "de", mode: "finalize")
        let store = AppShellTestHistoryStore(loadResult: [legacyEntry])
        store.retireError = AppShellTestHistoryStoreError.deleteFailed
        let initialHistory: [TranscriptHistoryEntry] = []
        let importCallCount = SendableTestCounter()
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            loadPersistentHistory: { [legacyEntry] },
            importLegacyHistory: { entries in
                let count = importCallCount.increment()
                return count == 1 ? entries.count : 0
            }
        )

        await controller.loadHistory()
        XCTAssertEqual(controller.transcriptHistory, [legacyEntry])
        XCTAssertEqual(importCallCount.value, 1)
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 0)

        store.retireError = nil
        await controller.loadHistory()
        XCTAssertEqual(controller.transcriptHistory, [legacyEntry])
        XCTAssertEqual(importCallCount.value, 2)
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 1)
    }

    func testLegacyFileChangedByOlderAppIsPreservedAfterPriorImport() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-old-writer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sourceURL = AppShellStoragePaths.historyStorageURL(rootDirectory: root)
        let runtime = DictationRuntime(storageRootDirectory: root)
        let id = UUID()
        let original = TranscriptHistoryEntry(
            id: id, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            text: "Original", languageCode: "de", mode: "finalize")
        let sqliteOnly = TranscriptHistoryEntry(
            id: UUID(), createdAt: original.createdAt.addingTimeInterval(1),
            text: "Nur SQLite", languageCode: "de", mode: "finalize")
        _ = try makeJobPersistenceAdapter(for: runtime).importLegacyHistoryEntries([original, sqliteOnly])
        let changed = TranscriptHistoryEntry(
            id: id, createdAt: original.createdAt,
            text: "Änderung der alten App", languageCode: "de", mode: "finalize")
        let legacyOnly = TranscriptHistoryEntry(
            id: UUID(), createdAt: original.createdAt.addingTimeInterval(2),
            text: "Nur alte App", languageCode: "de", mode: "finalize")
        let sourceData = try JSONEncoder().encode([changed, legacyOnly])
        try sourceData.write(to: sourceURL)
        let initialHistory: [TranscriptHistoryEntry] = []
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: TranscriptHistoryStore(fileURL: sourceURL),
            initialTranscriptHistory: initialHistory,
            loadPersistentHistory: { try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries() },
            importLegacyHistory: { try makeJobPersistenceAdapter(for: runtime).importLegacyHistoryEntries($0) },
            appendDiagnostic: { diagnostics.append($0) })

        await controller.loadHistory()

        XCTAssertEqual(try Data(contentsOf: sourceURL), sourceData)
        XCTAssertEqual(controller.transcriptHistory, [legacyOnly, sqliteOnly, original])
        XCTAssertEqual(Set(try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries().map(\.text)), ["Original", "Nur SQLite"])
        XCTAssertTrue(diagnostics.contains { $0.contains("Abgleich ist erforderlich") })
        XCTAssertTrue(diagnostics.contains { $0.contains("gespeicherte Version in SQLite") })
        XCTAssertThrowsError(try makeJobPersistenceAdapter(for: runtime).deleteHistoryJob(id: sqliteOnly.id))
    }

    func testLoadHistoryReconcilesCompletedJobResultsAndUsesPersistentTextAsCanonical() async {
        let sharedID = UUID()
        let savedEntry = TranscriptHistoryEntry(
            id: sharedID,
            createdAt: Date(timeIntervalSince1970: 10),
            text: "stale history text",
            languageCode: "de",
            mode: "finalize"
        )
        let recoveredEntry = TranscriptHistoryEntry(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 20),
            text: "job persisted before app exit",
            languageCode: "en",
            mode: "streaming"
        )
        let persistentVersion = TranscriptHistoryEntry(
            id: sharedID,
            createdAt: Date(timeIntervalSince1970: 11),
            text: "canonical job result",
            languageCode: "de",
            mode: "finalize"
        )
        let store = AppShellTestHistoryStore(loadResult: [savedEntry])
        let initialHistory: [TranscriptHistoryEntry] = []
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            loadPersistentHistory: { [persistentVersion, recoveredEntry] },
            appendDiagnostic: { diagnostics.append($0) }
        )

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [recoveredEntry, persistentVersion])
        XCTAssertEqual(store.retiredLegacyHistoryCallCount, 1)
        XCTAssertTrue(diagnostics.contains("1 abgeschlossene Diktate aus dem Job-Speicher wiederhergestellt."))
    }

    func testSlowLoadMergesNewFinalTranscriptWithPersistedHistory() async {
        let persisted = TranscriptHistoryEntry(text: "older result", languageCode: "de", mode: "finalize")
        let gate = BlockingHistoryOperation()
        let controller = makeController(
            loadPersistentHistory: {
                gate.waitUntilReleased()
                return [persisted]
            }
        )

        let load = Task { await controller.loadHistory() }
        await gate.waitUntilStarted()
        controller.handleFinalTranscript(FinalTranscriptEvent(
            text: "new result",
            languageCode: "de",
            mode: .finalize,
            deliveryOutcome: .historyOnlyNoTarget
        ))
        gate.release()
        await load.value

        XCTAssertEqual(controller.transcriptHistory.first?.text, "new result")
        XCTAssertTrue(controller.transcriptHistory.contains(where: { $0.id == persisted.id }))
        XCTAssertEqual(controller.transcriptHistory.map(\.text), ["new result", "older result"])
    }

    func testLateDeliveryOutcomeWinsOverStaleHistoryLoadForSameRevision() async {
        let revisionID = UUID()
        let stalePendingEntry = TranscriptHistoryEntry(
            id: revisionID,
            createdAt: Date().addingTimeInterval(-10),
            text: "old result",
            languageCode: "de",
            mode: "finalize",
            deliveryStatus: .pending,
            deliveryFailureDetail: nil)
        let gate = BlockingHistoryOperation()
        let controller = makeController(
            loadPersistentHistory: {
                gate.waitUntilReleased()
                return [stalePendingEntry]
            }
        )

        let load = Task { await controller.loadHistory() }
        await gate.waitUntilStarted()
        controller.handleFinalTranscript(FinalTranscriptEvent(
            text: "new result",
            languageCode: stalePendingEntry.languageCode,
            mode: .finalize,
            deliveryOutcome: .copiedToClipboard,
            jobID: revisionID))
        gate.release()
        await load.value

        XCTAssertEqual(controller.transcriptHistory.count, 1)
        XCTAssertEqual(controller.transcriptHistory[0].id, revisionID)
        XCTAssertEqual(controller.transcriptHistory[0].text, "new result")
        XCTAssertEqual(controller.transcriptHistory[0].deliveryStatus, .copiedToClipboard)
    }

    func testLoadRetentionDeletionRunsOffMainActorAndFailedDeletionStaysVisible() async {
        let expired = TranscriptHistoryEntry(
            createdAt: Date(timeIntervalSince1970: 1),
            text: "keep when delete fails",
            languageCode: "de",
            mode: "finalize"
        )
        var diagnostics: [String] = []
        let controller = makeController(
            historyStore: AppShellTestHistoryStore(loadResult: [expired]),
            currentHistoryRetentionPolicy: { .sevenDays },
            loaderDeletePersistentJob: { _ in
                XCTAssertFalse(Thread.isMainThread)
                throw AppShellTestHistoryStoreError.deleteFailed
            },
            loadPersistentHistory: { [expired] },
            appendDiagnostic: { diagnostics.append($0) }
        )

        await controller.loadHistory()

        XCTAssertEqual(controller.transcriptHistory, [expired])
        XCTAssertTrue(diagnostics.contains { $0.contains("konnte nicht gelöscht werden") })
    }

    func testRetentionDeletedFinalTranscriptDoesNotReappearFromOverlay() async {
        let jobID = UUID()
        let expiredPersistentVersion = TranscriptHistoryEntry(
            id: jobID,
            createdAt: Date(timeIntervalSince1970: 1),
            text: "expired persisted version",
            languageCode: "de",
            mode: "finalize"
        )
        let recentEntries = (0..<500).map { index in
            TranscriptHistoryEntry(
                createdAt: Date(timeIntervalSinceNow: -Double(index)),
                text: "recent \(index)",
                languageCode: "de",
                mode: "finalize"
            )
        }
        let controller = makeController(
            currentHistoryRetentionPolicy: { .sevenDays },
            loaderDeletePersistentJob: { _ in },
            loadPersistentHistory: { [expiredPersistentVersion] + recentEntries }
        )

        controller.handleFinalTranscript(FinalTranscriptEvent(
            text: "new final",
            languageCode: "de",
            mode: .finalize,
            deliveryOutcome: .historyOnlyNoTarget,
            jobID: jobID
        ))
        XCTAssertTrue(controller.transcriptHistory.contains(where: { $0.id == jobID }))

        await controller.loadHistory()

        XCTAssertFalse(controller.transcriptHistory.contains(where: { $0.id == jobID }))
        XCTAssertEqual(controller.transcriptHistory.count, 500)
    }

    func testSlowLoadCannotRestoreExplicitlyDeletedHistoryEntry() async {
        let entry = TranscriptHistoryEntry(text: "deleted", languageCode: "de", mode: "finalize")
        let gate = BlockingHistoryOperation()
        let controller = makeController(
            initialTranscriptHistory: [entry],
            loadPersistentHistory: {
                gate.waitUntilReleased()
                return [entry]
            }
        )

        let load = Task { await controller.loadHistory() }
        await gate.waitUntilStarted()
        controller.removeHistoryEntry(entry.id)
        gate.release()
        await load.value

        XCTAssertTrue(controller.transcriptHistory.isEmpty)
    }

    func testSlowLoadCannotRestoreClearedHistory() async throws {
        let entry = TranscriptHistoryEntry(text: "cleared", languageCode: "de", mode: "finalize")
        let gate = BlockingHistoryOperation()
        let controller = makeController(
            initialTranscriptHistory: [entry],
            loadPersistentHistory: {
                gate.waitUntilReleased()
                return [entry]
            }
        )

        let load = Task { await controller.loadHistory() }
        await gate.waitUntilStarted()
        controller.clearHistory()
        gate.release()
        await load.value

        for _ in 0..<100 where !controller.transcriptHistory.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.transcriptHistory.isEmpty)
    }

    func testClearDuringInitialLoadDeletesPersistentHistoryJobs() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-clear-during-load-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = DictationRuntime(storageRootDirectory: root)
        let jobs = makeJobPersistenceAdapter(for: runtime)
        let entry = TranscriptHistoryEntry(text: "must be deleted", languageCode: "de", mode: "finalize")
        _ = try jobs.importLegacyHistoryEntries([entry])
        let gate = BlockingHistoryOperation()
        let controller = makeController(
            deletePersistentJob: { try jobs.deleteHistoryJob(id: $0) },
            loaderDeletePersistentJob: { try jobs.deleteHistoryJob(id: $0) },
            loadPersistentHistory: {
                gate.waitUntilReleased()
                return try jobs.loadCompletedHistoryEntries()
            }
        )

        let load = Task { await controller.loadHistory() }
        await gate.waitUntilStarted()
        controller.clearHistory()
        gate.release()
        await load.value

        var persistentEntries = try jobs.loadCompletedHistoryEntries()
        for _ in 0..<100 where !persistentEntries.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            persistentEntries = try jobs.loadCompletedHistoryEntries()
        }

        XCTAssertTrue(persistentEntries.isEmpty)
        XCTAssertTrue(controller.transcriptHistory.isEmpty)
    }

    func testFinalTranscriptDuringDeferredClearRemainsVisible() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-final-during-clear-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = DictationRuntime(storageRootDirectory: root)
        let jobs = makeJobPersistenceAdapter(for: runtime)
        let oldEntry = TranscriptHistoryEntry(text: "old history", languageCode: "de", mode: "finalize")
        _ = try jobs.importLegacyHistoryEntries([oldEntry])
        let initialLoadGate = BlockingHistoryOperation()
        let clearDeleteGate = BlockingHistoryOperation()
        var diagnostics: [String] = []
        let controller = makeController(
            deletePersistentJob: { try jobs.deleteHistoryJob(id: $0) },
            loaderDeletePersistentJob: { id in
                clearDeleteGate.waitUntilReleased()
                try jobs.deleteHistoryJob(id: id)
            },
            loadPersistentHistory: {
                initialLoadGate.waitUntilReleased()
                return try jobs.loadCompletedHistoryEntries()
            },
            appendDiagnostic: { diagnostics.append($0) }
        )

        let load = Task { await controller.loadHistory() }
        await initialLoadGate.waitUntilStarted()
        controller.clearHistory()
        initialLoadGate.release()
        await load.value
        await clearDeleteGate.waitUntilStarted()

        let newEntry = TranscriptHistoryEntry(text: "new dictation", languageCode: "de", mode: "finalize")
        controller.handleFinalTranscript(FinalTranscriptEvent(
            text: newEntry.text,
            languageCode: newEntry.languageCode,
            mode: .finalize,
            deliveryOutcome: .historyOnlyNoTarget,
            jobID: newEntry.id
        ))
        clearDeleteGate.release()

        for _ in 0..<100 where !diagnostics.contains("History geleert") {
            try await Task.sleep(for: .milliseconds(10))
        }
        let persistentEntries = try jobs.loadCompletedHistoryEntries()

        XCTAssertTrue(diagnostics.contains("History geleert"))
        XCTAssertFalse(persistentEntries.contains(where: { $0.id == oldEntry.id }))
        XCTAssertTrue(controller.transcriptHistory.contains(where: { $0.id == newEntry.id }))
    }

    func testSearchDuringClearStillReportsCommittedDeletions() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-search-clear-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let jobs = makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: root))
        let entry = TranscriptHistoryEntry(text: "delete me", languageCode: "de", mode: "finalize")
        _ = try jobs.importLegacyHistoryEntries([entry])
        let loadGate = BlockingHistoryOperation()
        let deleteGate = BlockingHistoryOperation()
        var observedDeletedIDs = Set<UUID>()
        let controller = makeController(
            initialTranscriptHistory: [entry],
            loaderDeletePersistentJob: { id in
                deleteGate.waitUntilReleased()
                try jobs.deleteHistoryJob(id: id)
            },
            loadPersistentHistory: {
                loadGate.waitUntilReleased()
                return try jobs.loadCompletedHistoryEntries()
            },
            historyDeletionApplied: { ids, _ in observedDeletedIDs.formUnion(ids) })
        let load = Task { await controller.loadHistory() }
        await loadGate.waitUntilStarted()
        controller.clearHistory()
        loadGate.release()
        await load.value
        await deleteGate.waitUntilStarted()
        controller.searchHistory("delete")
        deleteGate.release()
        for _ in 0..<100 where !observedDeletedIDs.contains(entry.id) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(observedDeletedIDs.contains(entry.id))
        XCTAssertNil(controller.latestHistoryEntry)
        XCTAssertFalse(try jobs.loadCompletedHistoryEntries().contains { $0.id == entry.id })
    }

    func testConcurrentHistoryLoadsSerializeLegacyImport() async {
        let legacy = TranscriptHistoryEntry(text: "legacy", languageCode: "de", mode: "finalize")
        let probe = HistoryLoadConcurrencyProbe()
        let controller = makeController(
            historyStore: AppShellTestHistoryStore(loadResult: [legacy]),
            loadPersistentHistory: { [legacy] },
            importLegacyHistory: { entries in
                probe.performImport()
                return entries.count
            }
        )

        async let firstLoad: Void = controller.loadHistory()
        async let secondLoad: Void = controller.loadHistory()
        _ = await (firstLoad, secondLoad)

        XCTAssertEqual(probe.maximumConcurrentImports, 1)
        XCTAssertEqual(probe.importCount, 2)
    }

    func testHandleFinalTranscriptTrimsTextAndLogsOutcome() {
        let store = AppShellTestHistoryStore(loadResult: [])
        let initialHistory: [TranscriptHistoryEntry] = []
        var diagnostics: [String] = []
        var audits: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            currentHistoryRetentionPolicy: { .forever },
            appendDiagnostic: { diagnostics.append($0) },
            appendAudit: { audits.append($0) }
        )

        controller.handleFinalTranscript(
            FinalTranscriptEvent(
                text: "  Hallo Welt  ",
                languageCode: "de",
                mode: .streaming,
                deliveryOutcome: .historyOnlyNoTarget
            )
        )

        XCTAssertEqual(controller.transcriptHistory.first?.text, "Hallo Welt")
        XCTAssertEqual(controller.transcriptHistory.first?.mode, "streaming")
        XCTAssertTrue(
            diagnostics.contains("Finales Transkript ohne Ziel nur in der History gespeichert.")
        )
        XCTAssertEqual(audits.last, "transcript.final language=de mode=streaming chars=10")
    }

    func testFinalTranscriptWhileSearchingStillReportsDeliveryAndAudit() {
        var diagnostics: [String] = []
        var audits: [String] = []
        let controller = makeController(
            browser: EmptyHistoryBrowser(),
            appendDiagnostic: { diagnostics.append($0) },
            appendAudit: { audits.append($0) })
        controller.searchHistory("andere Suche")

        controller.handleFinalTranscript(FinalTranscriptEvent(
            text: "Hallo Welt", languageCode: "de", mode: .streaming,
            deliveryOutcome: .historyOnlyNoTarget))

        XCTAssertEqual(controller.latestHistoryEntry?.text, "Hallo Welt")
        XCTAssertTrue(diagnostics.contains("Finales Transkript ohne Ziel nur in der History gespeichert."))
        XCTAssertEqual(audits.last, "transcript.final language=de mode=streaming chars=10")
    }

    func testActivatingRevisionDoesNotBlockMainActorDuringStorageWork() async throws {
        let gate = BlockingHistoryOperation()
        let controller = makeController(browser: BlockingRevisionBrowser(gate: gate))
        let activation = Task {
            try await controller.activateResultRevision(jobID: UUID(), revisionID: UUID())
        }
        await gate.waitUntilStarted()
        // This call is main-actor isolated and must remain usable while storage is waiting.
        controller.handleFinalTranscript(FinalTranscriptEvent(
            text: "Währenddessen", languageCode: "de", mode: .finalize,
            deliveryOutcome: .historyOnlyNoTarget))
        XCTAssertEqual(controller.latestHistoryEntry?.text, "Währenddessen")
        gate.release()
        try await activation.value
    }

    func testHandleFinalTranscriptIgnoresWhitespaceOnlyText() {
        var audits: [String] = []
        let controller = makeController(appendAudit: { audits.append($0) })

        controller.handleFinalTranscript(
            FinalTranscriptEvent(
                text: " \n\t ",
                languageCode: "de",
                mode: .finalize,
                deliveryOutcome: .historyOnlyNoTarget
            )
        )

        XCTAssertTrue(controller.transcriptHistory.isEmpty)
        XCTAssertTrue(audits.isEmpty)
    }

    func testHandleFinalTranscriptUsesDurableJobID() {
        let jobID = UUID()
        let initialHistory: [TranscriptHistoryEntry] = []
        let controller = makeController(
            initialTranscriptHistory: initialHistory
        )

        controller.handleFinalTranscript(
            FinalTranscriptEvent(
                text: "hello",
                languageCode: "en",
                mode: .finalize,
                deliveryOutcome: .historyOnlyNoTarget,
                jobID: jobID
            )
        )

        XCTAssertEqual(controller.transcriptHistory.first?.id, jobID)
    }

    func testCopyHistoryEntryAndCopyAllHistoryToClipboard() throws {
        let olderEntry = TranscriptHistoryEntry(
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            text: "old",
            languageCode: "de",
            mode: "finalize"
        )
        let newerEntry = TranscriptHistoryEntry(
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            text: "new",
            languageCode: "en",
            mode: "streaming"
        )
        let initialHistory = [olderEntry, newerEntry]
        var diagnostics: [String] = []
        let pasteboard = StubHistoryClipboard()
        let controller = makeController(
            clipboard: pasteboard,
            initialTranscriptHistory: initialHistory,
            appendDiagnostic: { diagnostics.append($0) }
        )

        controller.copyHistoryEntry(newerEntry)
        XCTAssertEqual(pasteboard.lastString, "new")

        let historyFormatter = DateFormatter()
        historyFormatter.dateStyle = .short
        historyFormatter.timeStyle = .medium
        historyFormatter.locale = .current
        historyFormatter.timeZone = .current
        let expectedHistory = [
            "[\(historyFormatter.string(from: newerEntry.createdAt))] [\(newerEntry.mode)] [\(newerEntry.languageCode)] \(newerEntry.text)",
            "[\(historyFormatter.string(from: olderEntry.createdAt))] [\(olderEntry.mode)] [\(olderEntry.languageCode)] \(olderEntry.text)",
        ].joined(separator: "\n")

        controller.copyAllHistoryToClipboard()
        XCTAssertEqual(pasteboard.lastString, expectedHistory)

        XCTAssertEqual(controller.transcriptHistory, [olderEntry, newerEntry])
        XCTAssertTrue(
            diagnostics.contains("History-Eintrag kopiert: \(newerEntry.id.uuidString.prefix(8))")
        )
        XCTAssertTrue(diagnostics.contains("Gesamte History in Zwischenablage kopiert"))
    }

    func testRemoveHistoryEntryAndClearHistoryUseDurableRepository() {
        let firstEntry = TranscriptHistoryEntry(
            text: "first",
            languageCode: "de",
            mode: "streaming"
        )
        let secondEntry = TranscriptHistoryEntry(
            text: "second",
            languageCode: "en",
            mode: "finalize"
        )
        let store = AppShellTestHistoryStore(loadResult: [])
        let initialHistory = [firstEntry, secondEntry]
        var diagnostics: [String] = []
        var audits: [String] = []
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            appendDiagnostic: { diagnostics.append($0) },
            appendAudit: { audits.append($0) }
        )

        controller.removeHistoryEntry(firstEntry.id)
        XCTAssertEqual(controller.transcriptHistory, [secondEntry])
        XCTAssertEqual(controller.latestHistoryEntry?.id, secondEntry.id)

        controller.clearHistory()
        XCTAssertEqual(controller.transcriptHistory, [])
        XCTAssertNil(controller.latestHistoryEntry)
        XCTAssertTrue(diagnostics.contains("History geleert"))
        XCTAssertTrue(audits.contains("history.clear"))
    }

    func testRemovingHistoryEntryReportsDeletedIDAndRemainingEntries() {
        let entry = TranscriptHistoryEntry(text: "remove", languageCode: "de", mode: "finalize")
        let store = AppShellTestHistoryStore(loadResult: [])
        let loader = TranscriptHistoryLoader(
            browser: nil,
            historyStore: store,
            loadPersistentHistory: { [] },
            importLegacyHistory: { $0.count },
            deletePersistentJob: { _ in },
            retireLegacyHistory: {}
        )
        var observedDeletedIDs: Set<UUID> = []
        var observedRemainingEntries: [TranscriptHistoryEntry] = []
        let controller = TranscriptHistoryController(
            historyLoader: loader,
            historyStore: store,
            clipboard: StubHistoryClipboard(),
            initialTranscriptHistory: [entry],
            currentHistoryRetentionPolicy: { .forever },
            deletePersistentJob: { _ in },
            historyDeletionApplied: { deletedIDs, remainingEntries in
                observedDeletedIDs = deletedIDs
                observedRemainingEntries = remainingEntries
            },
            appendDiagnostic: { _ in },
            appendAudit: { _ in }
        )

        controller.removeHistoryEntry(entry.id)

        XCTAssertEqual(observedDeletedIDs, [entry.id])
        XCTAssertTrue(observedRemainingEntries.isEmpty)
    }

    func testDeleteFailureRetainsHistoryEntryAndSuccessfulBatchRemovals() {
        let failedEntry = TranscriptHistoryEntry(text: "keep", languageCode: "de", mode: "finalize")
        let removedEntry = TranscriptHistoryEntry(text: "remove", languageCode: "de", mode: "finalize")
        let initialHistory = [failedEntry, removedEntry]
        var diagnostics: [String] = []
        let store = AppShellTestHistoryStore(loadResult: [])
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            deletePersistentJob: { id in
                if id == failedEntry.id { throw AppShellTestHistoryStoreError.deleteFailed }
            },
            appendDiagnostic: { diagnostics.append($0) }
        )

        controller.clearHistory()

        XCTAssertEqual(controller.transcriptHistory, [failedEntry])
        XCTAssertTrue(diagnostics.contains { $0.contains("konnte nicht gelöscht werden") })
    }

    func testLegacyHistoryEntryCanBeRemovedWhenPersistentJobIsAbsent() {
        let legacyEntry = TranscriptHistoryEntry(text: "legacy", languageCode: "de", mode: "finalize")
        let initialHistory = [legacyEntry]
        var deletedIDs: [UUID] = []
        let store = AppShellTestHistoryStore(loadResult: [])
        let controller = makeController(
            historyStore: store,
            initialTranscriptHistory: initialHistory,
            deletePersistentJob: { deletedIDs.append($0) }
        )

        controller.removeHistoryEntry(legacyEntry.id)

        XCTAssertEqual(deletedIDs, [legacyEntry.id])
        XCTAssertTrue(controller.transcriptHistory.isEmpty)
    }

    func testRuntimeTreatsMissingDurableJobAsLegacyAndRemovesItsAudioJournal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-delete-\(UUID().uuidString)", isDirectory: true)
        let audioDirectory = root.appendingPathComponent("dictation-audio", isDirectory: true)
        let jobID = UUID()
        let journalURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: journalURL)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = DictationRuntime(storageRootDirectory: root)
        XCTAssertNoThrow(try makeJobPersistenceAdapter(for: runtime).deleteHistoryJob(id: jobID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journalURL.path))
    }

    func testRuntimeMarksJobsLeftCapturingByProcessExitAsInterrupted() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let now = Date()
        try repository.createJob(
            DictationJob(
                id: jobID,
                createdAt: now,
                updatedAt: now,
                state: .capturing,
                activeResultRevisionID: nil))
        let runtime = DictationRuntime(storageRootDirectory: root)

        XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).markOrphanedJobsInterrupted(), [jobID])
        XCTAssertEqual(try repository.job(id: jobID).state, .interrupted)
    }

    func testRecoveryListIncludesInterruptedJobBehindTenThousandCompletedJobs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recovery-large-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let oldID = UUID()
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(id: oldID, createdAt: Date(timeIntervalSince1970: 1),
                                   transcript: "saved", languageCode: "de", mode: "finalize")
        ])
        var oldJob = try repository.job(id: oldID)
        oldJob.state = .interrupted
        try repository.updateJob(oldJob)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let sql = """
            WITH RECURSIVE numbers(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM numbers WHERE n < 10000)
            INSERT INTO jobs(id, created_at, updated_at, state, active_result_revision_id)
            SELECT printf('00000000-0000-0000-0000-%012d', n), n + 100, n + 100, 'completed', NULL FROM numbers;
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        let recoverable = try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: root)).loadRecoverableDictations()
        XCTAssertEqual(recoverable.map(\.id), [oldID])
        XCTAssertEqual(recoverable.first?.state, .interrupted)
    }

    func testRecoveryListUsesConfirmedAudioAndKeepsInterruptedJobsWithoutAudio() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recovery-journal-inventory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let completeID = UUID(), missingID = UUID(), shortID = UUID(), interruptedID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try repository.importLegacyHistory([completeID, missingID, shortID, interruptedID].map {
            LegacyTranscriptRecord(id: $0, createdAt: timestamp, transcript: "saved", languageCode: "de", mode: "finalize")
        })
        for id in [completeID, shortID] {
            var attempt = try XCTUnwrap(repository.listAttempts(jobID: id).first)
            attempt.checkpointOffset = 2
            try repository.updateAttempt(attempt)
        }
        var interrupted = try repository.job(id: interruptedID)
        interrupted.state = .interrupted
        try repository.updateJob(interrupted)
        try Data(repeating: 0, count: 8).write(to: audioDirectory.appendingPathComponent("\(completeID.uuidString).f32"))
        try Data(repeating: 0, count: 4).write(to: audioDirectory.appendingPathComponent("\(shortID.uuidString).f32"))

        let entries = try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: root)).loadRecoverableDictations()
        XCTAssertEqual(Set(entries.map(\.id)), Set([completeID, interruptedID]))
        XCTAssertEqual(entries.first(where: { $0.id == completeID })?.hasConfirmedAudio, true)
        XCTAssertEqual(entries.first(where: { $0.id == interruptedID })?.hasConfirmedAudio, false)
    }

    func testHistoryIncludesResultBehindTenThousandUnfinishedJobs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-large-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let oldID = UUID()
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(id: oldID, createdAt: Date(timeIntervalSince1970: 1),
                                   transcript: "saved", languageCode: "de", mode: "finalize")
        ])
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        let sql = """
            WITH RECURSIVE numbers(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM numbers WHERE n < 10000)
            INSERT INTO jobs(id, created_at, updated_at, state, active_result_revision_id)
            SELECT printf('00000000-0000-0000-0000-%012d', n), n + 100, n + 100, 'interrupted', NULL FROM numbers;
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(database), SQLITE_OK)

        let history = try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: root)).loadCompletedHistoryEntries()
        XCTAssertEqual(history.map(\.id), [oldID])
        XCTAssertEqual(history.first?.text, "saved")
    }

    func testHistoryRetainsPreviousResultDuringAndAfterInterruptedReprocessing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-reprocess-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try SQLiteDictationJobRepository(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        let jobID = UUID()
        let originalDate = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(
                id: jobID, createdAt: originalDate, transcript: "Erhaltenes Ergebnis",
                languageCode: "de", mode: "finalize")
        ])
        let originalAttempt = try XCTUnwrap(repository.listAttempts(jobID: jobID).first)
        let now = Date()
        let reprocessAttempt = DictationProcessingAttempt(
            id: UUID(), jobID: jobID, pipeline: .reprocess, state: .running,
            configuration: originalAttempt.configuration, createdAt: now, updatedAt: now,
            checkpointStage: DictationProcessingCheckpointStage.asr.rawValue,
            checkpointOffset: 0, failureMessage: nil)
        try repository.beginAttempt(reprocessAttempt, updatedAt: now)

        let runtime = DictationRuntime(storageRootDirectory: root)
        XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries().map(\.text), ["Erhaltenes Ergebnis"])
        XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).markOrphanedJobsInterrupted(), [jobID])
        XCTAssertEqual(try repository.attempt(id: reprocessAttempt.id).state, .interrupted)
        XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries().map(\.text), ["Erhaltenes Ergebnis"])
        XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).loadRecoverableDictations().first?.state, .interrupted)
        XCTAssertTrue(try makeJobPersistenceAdapter(for: runtime).markOrphanedJobsInterrupted().isEmpty)

        try repository.beginJobDeletion(id: jobID, updatedAt: Date())
        XCTAssertTrue(try makeJobPersistenceAdapter(for: runtime).loadCompletedHistoryEntries().isEmpty)
    }

    func testRuntimeRemovesOnlyOrphanJournalsAndRecognizedTemporaryWAVs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-orphans-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let currentJobID = UUID()
        let now = Date()
        try repository.createJob(
            DictationJob(
                id: currentJobID,
                createdAt: now,
                updatedAt: now,
                state: .interrupted,
                activeResultRevisionID: nil))

        let retainedJournal = audioDirectory.appendingPathComponent("\(currentJobID.uuidString).f32")
        let orphanJournal = audioDirectory.appendingPathComponent("\(UUID().uuidString).f32")
        let temporaryWAV = audioDirectory.appendingPathComponent(
            "\(currentJobID.uuidString)-\(UUID().uuidString).wav")
        let unknownFloatFile = audioDirectory.appendingPathComponent("partial.f32")
        let unknownWAVFile = audioDirectory.appendingPathComponent("export.wav")
        for fileURL in [retainedJournal, orphanJournal, temporaryWAV, unknownFloatFile, unknownWAVFile] {
            try Data([1, 2, 3]).write(to: fileURL)
        }

        let runtime = DictationRuntime(storageRootDirectory: root)

        XCTAssertEqual(try makeJobPersistenceAdapter(for: runtime).cleanupOrphanedAudioArtifacts(), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedJournal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanJournal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryWAV.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownFloatFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownWAVFile.path))
    }

    func testAudioRetentionRemovesOnlyExpiredCompletedAudio() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-retention-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let oldCompletedID = UUID()
        let recentCompletedID = UUID()
        let interruptedID = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recentCreatedAt = now.addingTimeInterval(-6 * 24 * 60 * 60)
        let oldCreatedAt = now.addingTimeInterval(-8 * 24 * 60 * 60)
        _ = try repository.importLegacyHistory([
            LegacyTranscriptRecord(
                id: oldCompletedID,
                createdAt: oldCreatedAt,
                transcript: "old complete",
                languageCode: "de",
                mode: "finalize"
            ),
            LegacyTranscriptRecord(
                id: recentCompletedID,
                createdAt: recentCreatedAt,
                transcript: "recent complete",
                languageCode: "de",
                mode: "finalize"
            )
        ])
        try repository.createJob(
            DictationJob(
                id: interruptedID,
                createdAt: oldCreatedAt,
                updatedAt: oldCreatedAt,
                state: .interrupted,
                activeResultRevisionID: nil
            )
        )

        for jobID in [oldCompletedID, recentCompletedID, interruptedID] {
            try Data([1, 2, 3, 4]).write(
                to: audioDirectory.appendingPathComponent("\(jobID.uuidString).f32"),
                options: [.atomic]
            )
        }

        let maintenanceStore = DictationRuntimeFactory
            .makeInfrastructure(storageRootDirectory: root)
            .maintenanceStore
        try maintenanceStore.cleanupCompletedAudioJournals(policy: .sevenDays, now: now)

        XCTAssertFalse(FileManager.default.fileExists(
            atPath: audioDirectory.appendingPathComponent("\(oldCompletedID.uuidString).f32").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: audioDirectory.appendingPathComponent("\(recentCompletedID.uuidString).f32").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: audioDirectory.appendingPathComponent("\(interruptedID.uuidString).f32").path
        ))
    }

    func testPendingJobDeletionRemovesAudioAndCascadesMetadata() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pending-job-deletion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        try repository.createJob(
            DictationJob(
                id: jobID,
                createdAt: timestamp,
                updatedAt: timestamp,
                state: .deleting,
                activeResultRevisionID: nil
            )
        )
        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        try Data([1, 2, 3, 4]).write(to: audioURL)

        XCTAssertEqual(
            try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: root)).cleanupPendingJobDeletions(),
            [jobID]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertThrowsError(try repository.job(id: jobID))
    }

    func testDeleteHistoryJobMarksDurableJobAndRemovesItsAudio() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("delete-history-job-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let repository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        let jobID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        try repository.createJob(
            DictationJob(
                id: jobID,
                createdAt: timestamp,
                updatedAt: timestamp,
                state: .completed,
                activeResultRevisionID: nil
            )
        )
        let audioURL = audioDirectory.appendingPathComponent("\(jobID.uuidString).f32")
        try Data([1, 2, 3, 4]).write(to: audioURL)

        try makeJobPersistenceAdapter(for: DictationRuntime(storageRootDirectory: root)).deleteHistoryJob(id: jobID)

        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertThrowsError(try repository.job(id: jobID))
    }

    private func makeController(
        browser: (any HistoryBrowsing)? = nil,
        historyStore: TranscriptHistoryStoring = AppShellTestHistoryStore(loadResult: []),
        clipboard: HistoryClipboardWriting = StubHistoryClipboard(),
        initialTranscriptHistory: [TranscriptHistoryEntry] = [],
        currentHistoryRetentionPolicy: @escaping () -> HistoryRetentionPolicy = { .forever },
        deletePersistentJob: @escaping (UUID) throws -> Void = { _ in },
        loaderDeletePersistentJob: @escaping @Sendable (UUID) throws -> Void = { _ in },
        loadPersistentHistory: @escaping @Sendable () throws -> [TranscriptHistoryEntry] = { [] },
        importLegacyHistory: @escaping @Sendable ([TranscriptHistoryEntry]) throws -> Int = { $0.count },
        retireLegacyHistory: (@Sendable () throws -> Void)? = nil,
        historyDeletionApplied: @escaping @MainActor (Set<UUID>, [TranscriptHistoryEntry]) -> Void = { _, _ in },
        appendDiagnostic: @escaping @MainActor (String) -> Void = { _ in },
        appendAudit: @escaping (String) -> Void = { _ in }
    ) -> TranscriptHistoryController {
        let historyLoader = TranscriptHistoryLoader(
            browser: browser,
            historyStore: historyStore,
            loadPersistentHistory: loadPersistentHistory,
            importLegacyHistory: importLegacyHistory,
            deletePersistentJob: loaderDeletePersistentJob,
            retireLegacyHistory: retireLegacyHistory ?? { try historyStore.retireLegacyHistory() }
        )
        return TranscriptHistoryController(
            historyLoader: historyLoader,
            historyStore: historyStore,
            clipboard: clipboard,
            initialTranscriptHistory: initialTranscriptHistory,
            currentHistoryRetentionPolicy: currentHistoryRetentionPolicy,
            deletePersistentJob: deletePersistentJob,
            historyDeletionApplied: historyDeletionApplied,
            appendDiagnostic: appendDiagnostic,
            appendAudit: appendAudit
        )
    }

}

private struct EmptyHistoryBrowser: HistoryBrowsing {
    func historyPage(limit: Int, offset: Int, search: String) throws -> [TranscriptHistoryEntry] { [] }
    func recoveryPage(limit: Int, offset: Int) throws -> [RecoverableDictationSummary] { [] }
    func revisions(jobID: UUID) throws -> [DictationResultRevision] { [] }
    func activate(jobID: UUID, revisionID: UUID) throws {}
    func retentionImpact(history: HistoryRetentionPolicy, audio: AudioRetentionPolicy, now: Date) throws -> RetentionImpact {
        RetentionImpact(expiredJobs: [], additionalAudioCount: 0)
    }
}

private struct BlockingRevisionBrowser: HistoryBrowsing {
    let gate: BlockingHistoryOperation
    func historyPage(limit: Int, offset: Int, search: String) throws -> [TranscriptHistoryEntry] { [] }
    func recoveryPage(limit: Int, offset: Int) throws -> [RecoverableDictationSummary] { [] }
    func revisions(jobID: UUID) throws -> [DictationResultRevision] { [] }
    func activate(jobID: UUID, revisionID: UUID) throws { gate.waitUntilReleased() }
    func retentionImpact(history: HistoryRetentionPolicy, audio: AudioRetentionPolicy, now: Date) throws -> RetentionImpact {
        RetentionImpact(expiredJobs: [], additionalAudioCount: 0)
    }
}

private final class SendableTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

private final class BlockingHistoryOperation: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var released = false

    func waitUntilReleased() {
        condition.lock()
        started = true
        condition.broadcast()
        while !released {
            condition.wait()
        }
        condition.unlock()
    }

    func waitUntilStarted() async {
        while true {
            if isStarted() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    private func isStarted() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return started
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }
}

private final class HistoryLoadConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var activeImports = 0
    private var highestConcurrentImports = 0
    private var completedImports = 0

    var maximumConcurrentImports: Int {
        lock.lock()
        defer { lock.unlock() }
        return highestConcurrentImports
    }

    var importCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return completedImports
    }

    func performImport() {
        lock.lock()
        activeImports += 1
        highestConcurrentImports = max(highestConcurrentImports, activeImports)
        lock.unlock()

        Thread.sleep(forTimeInterval: 0.01)

        lock.lock()
        activeImports -= 1
        completedImports += 1
        lock.unlock()
    }
}

private final class StubHistoryClipboard: HistoryClipboardWriting {
    private(set) var clearContentsCallCount = 0
    private(set) var lastString: String?

    @discardableResult
    func clearContents() -> Int {
        clearContentsCallCount += 1
        lastString = nil
        return 1
    }

    @discardableResult
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        lastString = string
        return true
    }
}

#endif
