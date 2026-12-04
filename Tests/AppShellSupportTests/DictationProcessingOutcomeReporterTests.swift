import AIProcessingCore
import DictationOrchestrationCore
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class DictationProcessingOutcomeReporterTests: XCTestCase {
    func testProcessedOutcomePublishesOnlyForFinalStage() {
        let trace = ProcessingDiagnosticTrace()
        let reporter = makeReporter(
            trace: trace,
            resilience: LiveAIResilienceCoordinator(),
            now: { Date(timeIntervalSince1970: 1_000) })
        let outcome = AIProcessingOutcome.processed(text: "bearbeitet", modelID: "local-model")

        reporter.report(outcome, stage: .live)
        XCTAssertTrue(trace.messages.isEmpty)

        reporter.report(outcome, stage: .final)
        XCTAssertEqual(trace.messages, ["AI processing applied with model local-model."])
    }

    func testLiveFailureDiagnosticsAreDeduplicatedAndFinalFailuresAreNot() {
        let now = ProcessingDiagnosticClock(Date(timeIntervalSince1970: 1_000))
        let resilience = LiveAIResilienceCoordinator()
        let trace = ProcessingDiagnosticTrace()
        let reporter = makeReporter(trace: trace, resilience: resilience, now: { now.value })
        let outcome = AIProcessingOutcome.failedFallback(
            text: "Rohtext",
            modelID: "remote-model",
            reason: "network timeout")

        reporter.report(outcome, stage: .live)
        XCTAssertEqual(trace.messages, ["network timeout"])

        now.set(Date(timeIntervalSince1970: 1_011))
        reporter.report(outcome, stage: .live)
        XCTAssertEqual(trace.messages, ["network timeout"])

        now.set(Date(timeIntervalSince1970: 1_012))
        reporter.report(outcome, stage: .live)
        reporter.report(outcome, stage: .final)
        reporter.report(outcome, stage: .final)
        XCTAssertEqual(trace.messages, ["network timeout", "network timeout", "network timeout", "network timeout"])
    }

    func testBypassedOutcomeDoesNotPublishDiagnostic() {
        let trace = ProcessingDiagnosticTrace()
        let reporter = makeReporter(
            trace: trace,
            resilience: LiveAIResilienceCoordinator(),
            now: { Date(timeIntervalSince1970: 1_000) })

        reporter.report(.bypassed(text: "Rohtext", reason: "AI disabled"), stage: .live)
        reporter.report(.bypassed(text: "Rohtext", reason: "AI disabled"), stage: .final)

        XCTAssertTrue(trace.messages.isEmpty)
    }

    private func makeReporter(
        trace: ProcessingDiagnosticTrace,
        resilience: LiveAIResilienceCoordinator,
        now: @escaping @Sendable () -> Date
    ) -> DictationProcessingOutcomeReporter {
        DictationProcessingOutcomeReporter(
            liveAIResilienceCoordinator: resilience,
            now: now,
            publishDiagnostic: { trace.append($0) })
    }
}

private final class ProcessingDiagnosticTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var storedMessages: [String] = []

    var messages: [String] {
        lock.withLock { storedMessages }
    }

    func append(_ message: String) {
        lock.withLock { storedMessages.append(message) }
    }
}

private final class ProcessingDiagnosticClock: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Date

    init(_ value: Date) {
        storedValue = value
    }

    var value: Date {
        lock.withLock { storedValue }
    }

    func set(_ value: Date) {
        lock.withLock { storedValue = value }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
