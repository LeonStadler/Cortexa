import XCTest
@testable import AppShellSupport

final class DictationRuntimeEventHandlerStoreTests: XCTestCase {
    func testPublishingUsesTheLatestRegisteredHandler() {
        let store = DictationRuntimeEventHandlerStore()
        var received: [String] = []

        store.onDiagnostic = { received.append("initial:\($0)") }
        store.publishDiagnostic("first")
        store.onDiagnostic = { received.append("replacement:\($0)") }
        store.publishDiagnostic("second")

        XCTAssertEqual(received, ["initial:first", "replacement:second"])
    }
}
