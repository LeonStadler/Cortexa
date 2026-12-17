import Foundation
import XCTest
@testable import AppShellSupport

final class DictationSpeechEngineOperationGateTests: XCTestCase {
    func testFailedRunningPushStillUnblocksConcurrentCancellation() async throws {
        let gate = DictationSpeechEngineOperationGate()
        let observer = EngineGateTestObserver()
        let entered = expectation(description: "engine push entered")
        let token = try await gate.begin(sessionID: UUID())
        let push = Task {
            try await gate.push(token: token) {
                entered.fulfill()
                await observer.wait()
                throw EngineGateTestError.pushFailed
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        let cancel = Task {
            try await gate.invalidateAndCancel(token: token) { await observer.append("cancel") }
        }
        let deadline = Date().addingTimeInterval(2)
        while await gate.isActive(token) && Date() < deadline { await Task.yield() }
        let isActive = await gate.isActive(token)
        XCTAssertFalse(isActive)
        let beforeRelease = await observer.events
        XCTAssertTrue(beforeRelease.isEmpty)
        await observer.release()
        do {
            try await push.value
            XCTFail("The failing push must report its error.")
        } catch {
            XCTAssertEqual(error as? EngineGateTestError, .pushFailed)
        }
        try await cancel.value
        let events = await observer.events
        XCTAssertEqual(events, ["cancel"])
        _ = try await gate.begin(sessionID: UUID())
    }

    func testPushFailureReachesCallerAndDoesNotBlockCancellation() async throws {
        let gate = DictationSpeechEngineOperationGate()
        let token = try await gate.begin(sessionID: UUID())
        do {
            try await gate.push(token: token) { throw EngineGateTestError.pushFailed }
            XCTFail("The engine error must reach the caller.")
        } catch {
            XCTAssertEqual(error as? EngineGateTestError, .pushFailed)
        }
        try await gate.invalidateAndCancel(token: token) {}
        _ = try await gate.begin(sessionID: UUID())
    }

    func testInvalidationWaitsForRunningPushAndSeparatesSessions() async throws {
        let gate = DictationSpeechEngineOperationGate()
        let observer = EngineGateTestObserver()
        let started = expectation(description: "push started")
        let sessionID = UUID()
        let token = try await gate.begin(sessionID: sessionID)
        let push = Task { try await gate.push(token: token) {
            await observer.append("push-start")
            started.fulfill()
            await observer.wait()
            await observer.append("push-end")
        } }
        await fulfillment(of: [started], timeout: 2)
        do {
            try await gate.push(token: token) { await observer.append("concurrent-push") }
            XCTFail("Concurrent pushes must not be queued")
        } catch { XCTAssertEqual(error as? DictationSpeechEngineOperationGate.GateError, .pushAlreadyActive) }
        let cancel = Task { try await gate.invalidateAndCancel(token: token) { await observer.append("cancel") } }
        let deadline = Date().addingTimeInterval(2)
        while await gate.isActive(token) && Date() < deadline { await Task.yield() }
        let active = await gate.isActive(token)
        XCTAssertFalse(active)
        do {
            _ = try await gate.begin(sessionID: sessionID)
            XCTFail("A new session must wait for the previous cancel barrier")
        } catch { XCTAssertEqual(error as? DictationSpeechEngineOperationGate.GateError, .sessionActive) }
        do {
            try await gate.push(token: token) { await observer.append("late-push") }
            XCTFail("An invalidated session must reject pushes")
        } catch { XCTAssertEqual(error as? DictationSpeechEngineOperationGate.GateError, .staleSession) }
        let beforeRelease = await observer.events
        XCTAssertEqual(beforeRelease, ["push-start"])
        let secondCancel = Task { try await gate.invalidateAndCancel(token: token) { await observer.append("second-cancel") } }
        let secondDeadline = Date().addingTimeInterval(2)
        while await gate.closingWaiterCount == 0 && Date() < secondDeadline { await Task.yield() }
        let waiterCount = await gate.closingWaiterCount
        XCTAssertEqual(waiterCount, 1)
        await observer.release()
        try await push.value
        try await cancel.value
        try await secondCancel.value
        let afterCancel = await observer.events
        XCTAssertEqual(afterCancel, ["push-start", "push-end", "cancel"])
        let next = try await gate.begin(sessionID: sessionID)
        XCTAssertNotEqual(token, next)
        do {
            try await gate.push(token: token) {}
            XCTFail("The prior generation must not enter the new session")
        } catch { XCTAssertEqual(error as? DictationSpeechEngineOperationGate.GateError, .staleSession) }
        try await gate.invalidateAndCancel(token: next) {}
    }
}

private enum EngineGateTestError: Error {
    case pushFailed
}

private actor EngineGateTestObserver {
    private(set) var events: [String] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    func append(_ event: String) { events.append(event) }
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
