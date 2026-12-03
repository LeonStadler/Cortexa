import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class DictationRuntimeEventPublisherTests: XCTestCase {
    func testStatusPublisherRejectsStaleGenerationAndForeignSession() async {
        let publisher = DictationRuntimeEventPublisher()
        var receivedStatuses: [DictationRuntimeStatus] = []
        let statusDelivered = expectation(description: "current session status is delivered")
        publisher.onStatus = { status in
            XCTAssertTrue(Thread.isMainThread)
            receivedStatuses.append(status)
            statusDelivered.fulfill()
        }

        let oldSessionID = UUID()
        publisher.beginSession(sessionID: oldSessionID)
        let staleGeneration = publisher.currentStatusGeneration()
        let currentSessionID = UUID()
        publisher.beginSession(sessionID: currentSessionID)

        publisher.publishStatus(.error, ifSessionStatusGenerationIs: staleGeneration)
        publisher.publishStatus(.error, forSessionID: oldSessionID)
        publisher.publishStatus(.recording, forSessionID: currentSessionID)

        await fulfillment(of: [statusDelivered], timeout: 1)
        XCTAssertEqual(receivedStatuses, [.recording])
    }

    func testOrdinaryEventsStayOrderedAndArriveOnMainThread() async {
        let publisher = DictationRuntimeEventPublisher()
        var receivedEvents: [String] = []
        let eventsDelivered = expectation(description: "all runtime events are delivered")
        eventsDelivered.expectedFulfillmentCount = 6

        publisher.onDiagnostic = { value in
            XCTAssertTrue(Thread.isMainThread)
            receivedEvents.append("diagnostic:\(value)")
            eventsDelivered.fulfill()
        }
        publisher.onDebugEvent = { value in
            XCTAssertTrue(Thread.isMainThread)
            receivedEvents.append("debug:\(value)")
            eventsDelivered.fulfill()
        }
        publisher.onTranscript = { value in
            XCTAssertTrue(Thread.isMainThread)
            receivedEvents.append("transcript:\(value)")
            eventsDelivered.fulfill()
        }
        publisher.onFinalTranscript = { event in
            XCTAssertTrue(Thread.isMainThread)
            receivedEvents.append("final:\(event.text)")
            eventsDelivered.fulfill()
        }
        publisher.onSessionActivityChanged = { isActive in
            XCTAssertTrue(Thread.isMainThread)
            receivedEvents.append("session:\(isActive)")
            eventsDelivered.fulfill()
        }
        publisher.onPermissionInteractionFinished = {
            XCTAssertTrue(Thread.isMainThread)
            receivedEvents.append("permission")
            eventsDelivered.fulfill()
        }

        publisher.publishDiagnostic("ready")
        publisher.publishDebugEvent("trace")
        publisher.publishTranscript("partial")
        publisher.publishFinalTranscript(
            FinalTranscriptEvent(
                text: "done",
                languageCode: "de",
                mode: .finalize,
                deliveryOutcome: .inserted))
        publisher.publishSessionActivityChanged(true)
        publisher.publishPermissionInteractionFinished()

        await fulfillment(of: [eventsDelivered], timeout: 1)
        XCTAssertEqual(receivedEvents, [
            "diagnostic:ready",
            "debug:trace",
            "transcript:partial",
            "final:done",
            "session:true",
            "permission",
        ])
    }
}
