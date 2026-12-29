import ASRCore
import XCTest
@testable import AppShellSupport

@MainActor
final class SpeechModelRemovalActionCoordinatorTests: XCTestCase {
    func testRemovalActionAcquiresLeaseRemovesModelThenReleasesLease() async throws {
        let descriptor = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "whisper.standard"))
        let lease = SpeechModelRemovalLease(modelID: descriptor.id, token: UUID())
        var events: [String] = []
        let coordinator = SpeechModelRemovalActionCoordinator(
            operations: SpeechModelRemovalActionOperations(
                begin: { modelID in
                    events.append("begin:\(modelID)")
                    return lease
                },
                end: { endedLease in
                    XCTAssertEqual(endedLease, lease)
                    events.append("end")
                },
                remove: { removedDescriptor in
                    XCTAssertEqual(removedDescriptor, descriptor)
                    events.append("remove")
                },
                appendDiagnostic: { events.append("diagnostic:\($0)") }))

        await coordinator.remove(descriptor)

        XCTAssertEqual(events, ["begin:\(descriptor.id)", "remove", "end"])
    }

    func testRemovalFailureReleasesLeaseAndReportsDiagnostic() async throws {
        let descriptor = try XCTUnwrap(LocalVoiceModelCatalog.model(id: "whisper.standard"))
        let lease = SpeechModelRemovalLease(modelID: descriptor.id, token: UUID())
        var events: [String] = []
        let coordinator = SpeechModelRemovalActionCoordinator(
            operations: SpeechModelRemovalActionOperations(
                begin: { _ in
                    events.append("begin")
                    return lease
                },
                end: { endedLease in
                    XCTAssertEqual(endedLease, lease)
                    events.append("end")
                },
                remove: { _ in
                    events.append("remove")
                    throw SpeechModelRemovalActionTestError.failed
                },
                appendDiagnostic: { events.append("diagnostic:\($0)") }))

        await coordinator.remove(descriptor)

        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(Array(events.prefix(3)), ["begin", "remove", "end"])
        XCTAssertTrue(events[3].hasPrefix("diagnostic:Speech-Modell kann derzeit nicht entfernt werden:"))
        XCTAssertTrue(events[3].contains("failed"))
    }
}

private enum SpeechModelRemovalActionTestError: LocalizedError {
    case failed

    var errorDescription: String? { "failed" }
}
