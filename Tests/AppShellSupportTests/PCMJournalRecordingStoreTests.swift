import Foundation
import XCTest
@testable import AppShellSupport

final class PCMJournalRecordingStoreTests: XCTestCase {
    func testFinishFlushesBufferedAudioAndClearsFinishedSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-journal-recording-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let journalURL = root.appendingPathComponent("recording.pcm")
        let processQueue = DispatchQueue(label: "pcm-journal-recording-store-test")
        let store = PCMJournalRecordingStore(processQueue: processQueue)
        let jobID = UUID()
        let attemptID = UUID()
        let sessionID = UUID()
        let sessionCleared = expectation(description: "finished session cleared")

        try store.start(
            jobID: jobID,
            attemptID: attemptID,
            sessionID: sessionID,
            journalURL: journalURL,
            checkpointHandler: { _ in },
            failureHandler: { _, _, _ in XCTFail("Unexpected audio journal failure") })
        try store.append(sessionID: sessionID, samples: [0.25, -0.5])
        XCTAssertTrue(store.hasOpenJournal)

        store.finishAndClearSession(
            sessionID: sessionID,
            onError: { XCTFail("Unexpected audio journal finish error: \($0)") },
            onSessionCleared: { sessionCleared.fulfill() })
        await store.waitForFinish()
        await fulfillment(of: [sessionCleared], timeout: 2)

        XCTAssertFalse(store.hasOpenJournal)
        XCTAssertEqual(try Data(contentsOf: journalURL), encodedFloatSamples([0.25, -0.5]))
        XCTAssertThrowsError(try store.append(sessionID: sessionID, samples: [1]))
    }

    private func encodedFloatSamples(_ samples: [Float]) -> Data {
        var data = Data()
        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }
}
