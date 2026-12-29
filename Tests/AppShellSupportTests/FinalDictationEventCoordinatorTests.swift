import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class FinalDictationEventCoordinatorTests: XCTestCase {
    func testForwardsEachEventToHistoryThenDictionaryIncludingEmptyAndNonInsertResults() {
        var callOrder: [String] = []
        var historyEvents: [FinalTranscriptEvent] = []
        var dictionaryEvents: [FinalTranscriptEvent] = []
        let coordinator = FinalDictationEventCoordinator(
            operations: FinalDictationEventOperations(
                updateHistory: { event in
                    callOrder.append("history:\(event.jobID?.uuidString ?? "nil")")
                    historyEvents.append(event)
                },
                handleDictionaryCandidates: { event in
                    callOrder.append("dictionary:\(event.jobID?.uuidString ?? "nil")")
                    dictionaryEvents.append(event)
                }))
        let emptyJobID = UUID()
        let emptyEvent = FinalTranscriptEvent(
            text: "  \n",
            languageCode: "de",
            mode: .finalize,
            deliveryOutcome: .failed("no target"),
            jobID: emptyJobID)
        let historyOnlyJobID = UUID()
        let historyOnlyEvent = FinalTranscriptEvent(
            text: "Finaler Text",
            languageCode: "de",
            mode: .streaming,
            deliveryOutcome: .historyOnlyNoTarget,
            jobID: historyOnlyJobID)

        coordinator.handle(emptyEvent)
        coordinator.handle(historyOnlyEvent)

        XCTAssertEqual(callOrder, [
            "history:\(emptyJobID.uuidString)",
            "dictionary:\(emptyJobID.uuidString)",
            "history:\(historyOnlyJobID.uuidString)",
            "dictionary:\(historyOnlyJobID.uuidString)",
        ])
        XCTAssertEqual(historyEvents.count, 2)
        XCTAssertEqual(dictionaryEvents.count, 2)
        XCTAssertEqual(historyEvents[0].text, emptyEvent.text)
        XCTAssertEqual(dictionaryEvents[0].deliveryOutcome, .failed("no target"))
        XCTAssertEqual(historyEvents[1].jobID, historyOnlyJobID)
        XCTAssertEqual(dictionaryEvents[1].deliveryOutcome, .historyOnlyNoTarget)
    }
}
