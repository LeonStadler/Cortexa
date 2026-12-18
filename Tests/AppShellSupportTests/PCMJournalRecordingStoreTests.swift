import ASRCore
import AudioCore
import Foundation
import XCTest
@testable import AppShellSupport

final class PCMJournalRecordingStoreTests: XCTestCase {
    func testSecondStartCannotReplaceActiveJournalOrDiscardBufferedAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PCMJournalRecordingStore(audioProcessingQueue: AudioProcessingQueue(
            label: "pcm-journal-admission-test", qos: .userInitiated))
        let session = UUID()
        let first = root.appendingPathComponent("first.pcm")
        let second = root.appendingPathComponent("second.pcm")
        try store.start(jobID: UUID(), attemptID: UUID(), sessionID: session, journalURL: first,
                        checkpointHandler: { _ in }, failureHandler: { _, _, _ in }, writerLease: nil)
        try store.append(sessionID: session, samples: [0.25, -0.5])
        XCTAssertThrowsError(try store.start(
            jobID: UUID(), attemptID: UUID(), sessionID: UUID(), journalURL: second,
            checkpointHandler: { _ in }, failureHandler: { _, _, _ in }, writerLease: nil))
        try await store.finish()
        XCTAssertEqual(try Data(contentsOf: first), encodedFloatSamples([0.25, -0.5]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func testCaptureReservationStaysChargedThroughStoreBatchAndStalledCheckpoint() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-journal-budget-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let checkpointEntered = expectation(description: "journal checkpoint stalls")
        let checkpointGate = DispatchSemaphore(value: 0)
        let checkpointCounter = JournalCheckpointCounter()
        let budget = PCMJournalSampleBudget(maximumSamples: 16_000)
        let capture = BudgetTestCapture()
        let audioProcessingQueue = AudioProcessingQueue(
            label: "pcm-journal-budget-process",
            qos: .userInitiated)
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: audioProcessingQueue,
            maximumBufferedFrames: 32_000)
        let store = PCMJournalRecordingStore(audioProcessingQueue: audioProcessingQueue)
        let jobID = UUID()
        let sessionID = UUID()
        try store.start(
            jobID: jobID,
            attemptID: UUID(),
            sessionID: sessionID,
            journalURL: root.appendingPathComponent("recording.pcm"),
            checkpointHandler: { _ in
                if checkpointCounter.increment() == 1 {
                    checkpointEntered.fulfill()
                    checkpointGate.wait()
                }
            },
            failureHandler: { _, _, _ in XCTFail("Unexpected audio journal failure") },
            writerLease: nil)
        let overflow = expectation(description: "capture rejects the next sample at the aggregate cap")

        try captureCoordinator.start(
            sampleBudget: budget,
            handleChunk: { chunk in
                do {
                    try store.append(sessionID: sessionID, samples: chunk.pcm16kMonoFloat, sampleBudget: budget)
                } catch {
                    XCTFail("Unexpected append failure: \(error)")
                }
            },
            onOverflow: { overflow.fulfill() },
            onInvalidChunk: { XCTFail("Unexpected invalid capture chunk") },
            onInterruption: { _ in XCTFail("Unexpected capture interruption") })

        capture.emit(makeChunk(sampleCount: 8_000))
        capture.emit(makeChunk(sampleCount: 8_000))
        await fulfillment(of: [checkpointEntered], timeout: 2)
        XCTAssertEqual(budget.outstandingSamples, 16_000)

        capture.emit(makeChunk(sampleCount: 1))
        XCTAssertEqual(budget.outstandingSamples, 16_000)
        await fulfillment(of: [overflow], timeout: 2)

        checkpointGate.signal()
        try await captureCoordinator.stopAndDrain()
        try await store.finish()
        XCTAssertEqual(budget.outstandingSamples, 0)
    }

    func testJournalCheckpointsKeepUpWithRealtimeCaptureUnderSubsecondCheckpointDelay() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-journal-realtime-budget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let journalURL = root.appendingPathComponent("recording.pcm")
        let budget = PCMJournalSampleBudget(maximumSamples: 16_000)
        let capture = BudgetTestCapture()
        let audioProcessingQueue = AudioProcessingQueue(
            label: "pcm-journal-realtime-budget-process",
            qos: .userInitiated)
        let captureCoordinator = AudioCaptureSessionCoordinator(
            capture: capture,
            processingQueue: audioProcessingQueue,
            maximumBufferedFrames: 32_000)
        let store = PCMJournalRecordingStore(audioProcessingQueue: audioProcessingQueue)
        let checkpointCounter = JournalCheckpointCounter()
        let sessionID = UUID()
        let overflow = expectation(description: "realtime journal stays within its one-second reservation")
        overflow.isInverted = true

        try store.start(
            jobID: UUID(),
            attemptID: UUID(),
            sessionID: sessionID,
            journalURL: journalURL,
            checkpointHandler: { _ in
                checkpointCounter.increment()
                Thread.sleep(forTimeInterval: 0.09)
            },
            failureHandler: { _, _, _ in XCTFail("Unexpected audio journal failure") },
            writerLease: nil)
        try captureCoordinator.start(
            sampleBudget: budget,
            handleChunk: { chunk in
                do {
                    try store.append(sessionID: sessionID, samples: chunk.pcm16kMonoFloat, sampleBudget: budget)
                } catch {
                    XCTFail("Unexpected journal append failure: \(error)")
                }
            },
            onOverflow: { overflow.fulfill() },
            onInvalidChunk: { XCTFail("Unexpected invalid captured audio block") },
            onInterruption: { _ in XCTFail("Unexpected capture interruption") })

        for _ in 0..<50 {
            capture.emit(makeChunk(sampleCount: 341))
            try await Task.sleep(for: .milliseconds(21))
        }

        try await captureCoordinator.stopAndDrain()
        try await store.finish()
        await fulfillment(of: [overflow], timeout: 0.1)

        XCTAssertEqual(budget.outstandingSamples, 0)
        XCTAssertGreaterThan(checkpointCounter.count, 1)
        XCTAssertEqual(try Data(contentsOf: journalURL).count, 50 * 341 * MemoryLayout<Float>.size)
    }

    func testFinishFlushesBufferedAudioAndClearsFinishedSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-journal-recording-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let journalURL = root.appendingPathComponent("recording.pcm")
        let audioProcessingQueue = AudioProcessingQueue(
            label: "pcm-journal-recording-store-test",
            qos: .userInitiated)
        let store = PCMJournalRecordingStore(audioProcessingQueue: audioProcessingQueue)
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
            failureHandler: { _, _, _ in XCTFail("Unexpected audio journal failure") },
            writerLease: nil)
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

    private func makeChunk(sampleCount: Int) -> AudioChunk {
        let samples = [Float](repeating: 0.125, count: sampleCount)
        return AudioChunk(
            pcm16kMonoFloat: samples,
            sampleRate: 16_000,
            channelCount: 1,
            frameCount: sampleCount)
    }
}

private final class BudgetTestCapture: AudioCapture {
    var onChunk: ((AudioChunk) -> Void)?
    var onInterruption: (@Sendable (AudioInterruptionEvent) -> Void)?

    func requestPermissions() async -> Bool { true }
    func start(permit: AudioCaptureStartPermit, sessionID: UUID) throws {
        try permit.begin(sessionID: sessionID)
        try start()
        if permit.isCancelled {
            try stop()
            throw CancellationError()
        }
    }
    func start() throws {}
    func stop() throws {}

    func emit(_ chunk: AudioChunk) {
        onChunk?(chunk)
    }
}

private final class JournalCheckpointCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
