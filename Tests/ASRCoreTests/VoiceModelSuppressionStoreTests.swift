#if canImport(XCTest)
import Foundation
import XCTest
@testable import ASRCore

final class VoiceModelSuppressionStoreTests: XCTestCase {
    func testConcurrentStoresDoNotLoseSuppressionUpdates() {
        let suite = "VoiceModelSuppressionStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stores = [VoiceModelSuppressionStore(defaults: defaults), VoiceModelSuppressionStore(defaults: defaults)]
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            stores[index % stores.count].suppress("model-\(index).bin")
        }
        XCTAssertEqual(stores[0].suppressedFileNames(), Set((0..<100).map { "model-\($0).bin" }))
    }

    func testSuppressAndClearRoundTrip() {
        let defaults = UserDefaults(suiteName: "VoiceModelSuppressionStoreTests.\(UUID().uuidString)")!
        let store = VoiceModelSuppressionStore(defaults: defaults)

        XCTAssertTrue(store.suppressedFileNames().isEmpty)

        store.suppress("ggml-small.bin")
        XCTAssertEqual(store.suppressedFileNames(), ["ggml-small.bin"])

        store.clearSuppression(for: "ggml-small.bin")
        XCTAssertTrue(store.suppressedFileNames().isEmpty)
    }
}
#endif
