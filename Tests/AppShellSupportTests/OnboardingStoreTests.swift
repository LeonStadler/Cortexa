#if canImport(XCTest)
import ASRCore
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class OnboardingStoreTests: XCTestCase {
    func testMigrationMarksCompleteWhenStandardModelExists() throws {
        let suiteName = "OnboardingStoreTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let appName = "WisprLocalOnboardingTest-\(UUID().uuidString)"
        let appSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent("onboarding-application-support-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: appSupport) }
        let fileManager = ApplicationSupportTestFileManager(applicationSupportRoot: appSupport)
        let runtimeRoot = appSupport.appendingPathComponent(appName, isDirectory: true)
        let runtimeModels = runtimeRoot.appendingPathComponent("runtime/models", isDirectory: true)

        try fileManager.createDirectory(at: runtimeModels, withIntermediateDirectories: true)
        try Data([0x01]).write(to: runtimeModels.appendingPathComponent("ggml-base.bin"))

        let store = OnboardingStore(
            userDefaults: userDefaults,
            appVersion: "0.26.0",
            fileManager: fileManager
        )
        XCTAssertFalse(store.isComplete)

        store.migrateIfStandardModelAlreadyInstalled(appName: appName)
        XCTAssertTrue(store.isComplete)
    }

    func testMarkCompletePersistsAppVersion() {
        let suiteName = "OnboardingStoreTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = OnboardingStore(userDefaults: userDefaults, appVersion: "0.26.0")
        XCTAssertFalse(store.isComplete)

        store.markComplete()
        XCTAssertTrue(store.isComplete)
        XCTAssertEqual(
            userDefaults.string(forKey: OnboardingStore.completedVersionKey),
            "0.26.0"
        )
    }
}

private final class ApplicationSupportTestFileManager: FileManager {
    private let applicationSupportRoot: URL

    init(applicationSupportRoot: URL) {
        self.applicationSupportRoot = applicationSupportRoot
        super.init()
    }

    override func url(
        for directory: FileManager.SearchPathDirectory,
        in domain: FileManager.SearchPathDomainMask,
        appropriateFor url: URL?,
        create shouldCreate: Bool
    ) throws -> URL {
        guard directory == .applicationSupportDirectory else {
            return try super.url(
                for: directory,
                in: domain,
                appropriateFor: url,
                create: shouldCreate)
        }
        if shouldCreate {
            try createDirectory(at: applicationSupportRoot, withIntermediateDirectories: true)
        }
        return applicationSupportRoot
    }
}
#endif
