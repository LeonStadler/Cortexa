import ASRCore
import Foundation
import XCTest
@testable import AppShellSupport

final class DictationASREventCoordinatorTests: XCTestCase {
    func testPartialIsForwardedOnlyForTheCurrentSession() {
        let currentSessionID = UUID()
        let trace = ASREventTrace(currentSessionID: currentSessionID)
        let coordinator = makeCoordinator(trace: trace, failureHandled: nil)
        let partial = PartialTranscript(text: "aktueller Text", sequenceNumber: 1)

        coordinator.handle(.partial(sessionID: UUID(), partial))
        XCTAssertTrue(trace.partials.isEmpty)

        coordinator.handle(.partial(sessionID: currentSessionID, partial))
        XCTAssertEqual(trace.partials, [ASRPartialRecord(partial: partial, sessionID: currentSessionID)])
    }

    func testFailureAbortsTheOriginalSessionWithTheExistingMessage() async {
        let sessionID = UUID()
        let error = ASREventTestError.failed
        let trace = ASREventTrace(currentSessionID: sessionID)
        let failureHandled = expectation(description: "ASR failure abort is routed")
        let coordinator = makeCoordinator(trace: trace, failureHandled: failureHandled)

        coordinator.handle(.failure(sessionID: sessionID, error))

        await fulfillment(of: [failureHandled], timeout: 2)
        XCTAssertEqual(
            trace.aborts,
            [ASRAbortRecord(
                reason: "Live transcription failed: \(error.localizedDescription)",
                sessionID: sessionID)])
    }

    func testDiagnosticIsForwardedRegardlessOfSessionAndDoesNotAbort() {
        let trace = ASREventTrace(currentSessionID: nil)
        let coordinator = makeCoordinator(trace: trace, failureHandled: nil)
        let eventSessionID = UUID()

        coordinator.handle(.diagnostic(sessionID: eventSessionID, "engine diagnostic"))

        XCTAssertEqual(trace.diagnostics, ["engine diagnostic"])
        XCTAssertTrue(trace.aborts.isEmpty)
        XCTAssertTrue(trace.partials.isEmpty)
    }

    private func makeCoordinator(
        trace: ASREventTrace,
        failureHandled: XCTestExpectation?
    ) -> DictationASREventCoordinator {
        let sendableFailureExpectation = failureHandled.map(SendableASREventExpectation.init)
        return DictationASREventCoordinator(
            operations: DictationASREventOperations(
                currentSessionID: { trace.currentSessionID },
                handlePartial: { partial, sessionID in
                    trace.recordPartial(partial, sessionID: sessionID)
                },
                abortSession: { reason, sessionID in
                    trace.recordAbort(reason, sessionID: sessionID)
                    sendableFailureExpectation?.fulfill()
                },
                publishDiagnostic: { diagnostic in trace.recordDiagnostic(diagnostic) }))
    }
}

private struct ASRPartialRecord: Equatable {
    let partial: PartialTranscript
    let sessionID: UUID
}

private struct ASRAbortRecord: Equatable {
    let reason: String
    let sessionID: UUID
}

private enum ASREventTestError: Error {
    case failed
}

private final class ASREventTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCurrentSessionID: UUID?
    private var storedPartials: [ASRPartialRecord] = []
    private var storedAborts: [ASRAbortRecord] = []
    private var storedDiagnostics: [String] = []

    init(currentSessionID: UUID?) {
        storedCurrentSessionID = currentSessionID
    }

    var currentSessionID: UUID? {
        lock.withLock { storedCurrentSessionID }
    }

    var partials: [ASRPartialRecord] {
        lock.withLock { storedPartials }
    }

    var aborts: [ASRAbortRecord] {
        lock.withLock { storedAborts }
    }

    var diagnostics: [String] {
        lock.withLock { storedDiagnostics }
    }

    func recordPartial(_ partial: PartialTranscript, sessionID: UUID) {
        lock.withLock {
            storedPartials.append(ASRPartialRecord(partial: partial, sessionID: sessionID))
        }
    }

    func recordAbort(_ reason: String, sessionID: UUID) {
        lock.withLock { storedAborts.append(ASRAbortRecord(reason: reason, sessionID: sessionID)) }
    }

    func recordDiagnostic(_ diagnostic: String) {
        lock.withLock { storedDiagnostics.append(diagnostic) }
    }
}

private final class SendableASREventExpectation: @unchecked Sendable {
    private let expectation: XCTestExpectation

    init(_ expectation: XCTestExpectation) {
        self.expectation = expectation
    }

    func fulfill() {
        expectation.fulfill()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
