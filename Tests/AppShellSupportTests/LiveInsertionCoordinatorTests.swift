import XCTest
@testable import AppShellSupport

final class LiveInsertionCoordinatorTests: XCTestCase {
    func testDeliveryVersionRejectsSupersededSequenceAndOldGeneration() {
        let latest = LiveInsertionVersion(generation: 3, sequence: 9)

        XCTAssertTrue(latest.accepts(LiveInsertionResult(generation: 3, sequence: 9, text: "current")))
        XCTAssertFalse(latest.accepts(LiveInsertionResult(generation: 3, sequence: 8, text: "stale")))
        XCTAssertFalse(latest.accepts(LiveInsertionResult(generation: 2, sequence: 9, text: "old session")))
    }

    func testNewerPartialSupersedesAnOlderSlowAIResult() async {
        let firstStarted = LiveInsertionTestLatch()
        let releaseFirst = LiveInsertionTestLatch()
        let delivered = LiveInsertionTestRecorder()
        let generation: UInt64 = 1
        let coordinator = LiveInsertionCoordinator(
            process: { request in
                if request.sequence == 1 {
                    await firstStarted.open()
                    await releaseFirst.wait()
                }
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: "processed \(request.sequence)")
            },
            deliver: { result in await delivered.append(result) }
        )

        await coordinator.submit(request(generation: generation, sequence: 1))
        await firstStarted.wait()
        await coordinator.submit(request(generation: generation, sequence: 2))
        await releaseFirst.open()
        await coordinator.waitUntilIdle(generation: generation)

        let results = await delivered.recordedResults()
        XCTAssertEqual(results.map(\.sequence), [2])
        XCTAssertEqual(results.map(\.text), ["processed 2"])
    }

    func testNewerPartialCancelsSupersededProcessing() async {
        let firstStarted = LiveInsertionTestLatch()
        let firstCancelled = LiveInsertionTestLatch()
        let delivered = LiveInsertionTestRecorder()
        let generation: UInt64 = 1
        let coordinator = LiveInsertionCoordinator(
            process: { request in
                if request.sequence == 1 {
                    await firstStarted.open()
                    do {
                        try await Task.sleep(for: .seconds(30))
                    } catch {
                        await firstCancelled.open()
                    }
                }
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: "processed \(request.sequence)")
            },
            deliver: { result in await delivered.append(result) }
        )

        await coordinator.submit(request(generation: generation, sequence: 1))
        await firstStarted.wait()
        await coordinator.submit(request(generation: generation, sequence: 2))
        await firstCancelled.wait()
        await coordinator.waitUntilIdle(generation: generation)

        let results = await delivered.recordedResults()
        XCTAssertEqual(results.map(\.sequence), [2])
    }

    func testInvalidationCancelsProcessingAndRejectsLateSubmissions() async {
        let started = LiveInsertionTestLatch()
        let cancelled = LiveInsertionTestLatch()
        let delivered = LiveInsertionTestRecorder()
        let coordinator = LiveInsertionCoordinator(
            process: { request in
                if request.generation == 1 {
                    await started.open()
                    do {
                        try await Task.sleep(for: .seconds(30))
                    } catch {
                        await cancelled.open()
                    }
                }
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: request.text)
            },
            deliver: { result in await delivered.append(result) }
        )

        await coordinator.submit(request(generation: 1, sequence: 1))
        await started.wait()
        await coordinator.invalidate(before: 2)
        await cancelled.wait()
        await coordinator.submit(request(generation: 1, sequence: 2, text: "late"))
        await coordinator.submit(request(generation: 2, sequence: 1, text: "new"))
        await coordinator.waitUntilIdle(generation: 2)

        let results = await delivered.recordedResults()
        XCTAssertEqual(results.map(\.text), ["new"])
    }

    func testLateInvalidationDoesNotCancelNewGeneration() async {
        let started = LiveInsertionTestLatch()
        let release = LiveInsertionTestLatch()
        let delivered = LiveInsertionTestRecorder()
        let coordinator = LiveInsertionCoordinator(
            process: { request in
                await started.open()
                await release.wait()
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: request.text)
            },
            deliver: { result in await delivered.append(result) }
        )

        await coordinator.submit(request(generation: 2, sequence: 1, text: "new"))
        await started.wait()
        await coordinator.invalidate(before: 2)
        await release.open()
        await coordinator.waitUntilIdle(generation: 2)

        let results = await delivered.recordedResults()
        XCTAssertEqual(results.map(\.text), ["new"])
    }

    func testOldGenerationCannotDeliverAfterSessionChanges() async {
        let oldStarted = LiveInsertionTestLatch()
        let releaseOld = LiveInsertionTestLatch()
        let oldFinished = LiveInsertionTestLatch()
        let delivered = LiveInsertionTestRecorder()
        let oldGeneration: UInt64 = 1
        let newGeneration: UInt64 = 2
        let coordinator = LiveInsertionCoordinator(
            process: { request in
                if request.generation == oldGeneration {
                    await oldStarted.open()
                    await releaseOld.wait()
                    await oldFinished.open()
                }
                return LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: "processed \(request.text)")
            },
            deliver: { result in await delivered.append(result) }
        )

        await coordinator.submit(request(generation: oldGeneration, sequence: 1, text: "old"))
        await oldStarted.wait()
        await coordinator.submit(request(generation: newGeneration, sequence: 1, text: "new"))
        await coordinator.waitUntilIdle(generation: newGeneration)
        await releaseOld.open()
        await oldFinished.wait()

        let results = await delivered.recordedResults()
        XCTAssertEqual(results.map(\.generation), [newGeneration])
        XCTAssertEqual(results.map(\.text), ["processed new"])
    }

    func testLateSubmissionFromOlderGenerationCannotReplaceCurrentSession() async {
        let delivered = LiveInsertionTestRecorder()
        let coordinator = LiveInsertionCoordinator(
            process: { request in
                LiveInsertionResult(
                    generation: request.generation,
                    sequence: request.sequence,
                    text: "processed \(request.text)")
            },
            deliver: { result in await delivered.append(result) }
        )

        await coordinator.submit(request(generation: 2, sequence: 1, text: "current"))
        await coordinator.waitUntilIdle(generation: 2)
        await coordinator.submit(request(generation: 1, sequence: 99, text: "stale"))
        await coordinator.waitUntilIdle(generation: 2)

        let results = await delivered.recordedResults()
        XCTAssertEqual(results.map(\.generation), [2])
        XCTAssertEqual(results.map(\.text), ["processed current"])
    }

    private func request(
        generation: UInt64,
        sequence: UInt64,
        text: String = "partial"
    ) -> LiveInsertionRequest {
        LiveInsertionRequest(generation: generation, sequence: sequence, text: text)
    }
}

private actor LiveInsertionTestLatch {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor LiveInsertionTestRecorder {
    private(set) var results: [LiveInsertionResult] = []

    func append(_ result: LiveInsertionResult) {
        results.append(result)
    }

    func recordedResults() -> [LiveInsertionResult] {
        results
    }
}
