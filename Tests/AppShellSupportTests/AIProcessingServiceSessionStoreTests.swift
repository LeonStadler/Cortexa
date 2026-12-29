import AIProcessingCore
import XCTest
@testable import AppShellSupport

final class AIProcessingServiceSessionStoreTests: XCTestCase {
    func testProviderConfigurationChangesDoNotReplaceActiveSessionService() {
        let initialService = AIProcessingService(providers: [])
        let replacementService = AIProcessingService()
        let store = AIProcessingServiceSessionStore(initialService: initialService)
        let sessionID = UUID()

        XCTAssertTrue(store.beginSession(id: sessionID))
        store.updateConfiguredService(replacementService)

        XCTAssertTrue(store.service(forSessionID: sessionID)?.catalog().allModels.isEmpty == true)
        XCTAssertFalse(store.configured().catalog().allModels.isEmpty)
        XCTAssertNil(store.service(forSessionID: UUID()))
        XCTAssertFalse(store.beginSession(id: UUID()))

        XCTAssertTrue(store.endSession(id: sessionID))
        XCTAssertNil(store.service(forSessionID: sessionID))

        let nextSessionID = UUID()
        XCTAssertTrue(store.beginSession(id: nextSessionID))
        XCTAssertFalse(store.service(forSessionID: nextSessionID)?.catalog().allModels.isEmpty == true)
    }
}
