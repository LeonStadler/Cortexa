import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class SpeechModelRemovalLifecycleTests: XCTestCase {
    func testRemovalLeaseEndsOnlyAfterSuccessfulAsyncOperationSettles() async throws {
        let lease = SpeechModelRemovalLease(modelID: "whisper.standard", token: UUID())
        var endedLeases: [SpeechModelRemovalLease] = []
        var operationFinished = false

        try await withSpeechModelRemovalLease(
            modelID: lease.modelID,
            begin: { XCTAssertEqual($0, lease.modelID); return lease },
            end: { endedLeases.append($0) },
            operation: {
                try await Task.sleep(nanoseconds: 20_000_000)
                operationFinished = true
            })

        XCTAssertTrue(operationFinished)
        XCTAssertEqual(endedLeases, [lease])
    }

    func testRemovalLeaseEndsWhenAsyncOperationFails() async {
        let lease = SpeechModelRemovalLease(modelID: "whisper.standard", token: UUID())
        var endedLeases: [SpeechModelRemovalLease] = []

        do {
            try await withSpeechModelRemovalLease(
                modelID: lease.modelID,
                begin: { _ in lease },
                end: { endedLeases.append($0) },
                operation: { throw RemovalTestError.failed })
            XCTFail("The removal error should be propagated.")
        } catch RemovalTestError.failed {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(endedLeases, [lease])
    }
}

private enum RemovalTestError: Error {
    case failed
}
