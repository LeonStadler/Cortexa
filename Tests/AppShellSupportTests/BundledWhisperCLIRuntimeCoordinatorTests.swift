#if canImport(XCTest)
import ASRCore
import Foundation
import XCTest
@testable import AppShellSupport

final class BundledWhisperCLIRuntimeCoordinatorTests: XCTestCase {
    func testConcurrentPrepareRequestsShareOneInstallationOperation() async throws {
        let counter = PrepareOperationCounter()
        let expectedRuntime = makeRuntime()
        let coordinator = BundledWhisperCLIRuntimeCoordinator {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(50))
            return expectedRuntime
        }

        async let first = coordinator.prepare()
        async let second = coordinator.prepare()
        let runtimes = try await [first, second]

        XCTAssertEqual(runtimes, [expectedRuntime, expectedRuntime])
        let invocationCount = await counter.value()
        XCTAssertEqual(invocationCount, 1)
    }

    func testSuccessfulPrepareIsCached() async throws {
        let counter = PrepareOperationCounter()
        let expectedRuntime = makeRuntime()
        let coordinator = BundledWhisperCLIRuntimeCoordinator {
            await counter.increment()
            return expectedRuntime
        }

        let first = try await coordinator.prepare()
        let second = try await coordinator.prepare()

        XCTAssertEqual(first, expectedRuntime)
        XCTAssertEqual(second, expectedRuntime)
        let invocationCount = await counter.value()
        XCTAssertEqual(invocationCount, 1)
    }

    private func makeRuntime() -> InstalledWhisperRuntime {
        let root = URL(fileURLWithPath: "/tmp/cortexa-whisper-runtime", isDirectory: true)
        return InstalledWhisperRuntime(
            rootDirectoryURL: root,
            cliURL: root.appendingPathComponent("whisper-cli"),
            modelsDirectoryURL: root.appendingPathComponent("models", isDirectory: true),
            availableModelFileNames: ["ggml-base.bin"],
            defaultModelFileName: "ggml-base.bin",
            manifest: nil)
    }
}

private actor PrepareOperationCounter {
    private var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}
#endif
