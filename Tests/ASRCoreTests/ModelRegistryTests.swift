#if canImport(XCTest)
import CryptoKit
import Foundation
import XCTest
@testable import ASRCore

final class ModelRegistryTests: XCTestCase {
    func testFileChecksumAcrossChunkBoundariesAndEmptyFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("model.bin")
        for data in [Data(), Data((0..<2_100_123).map { UInt8(truncatingIfNeeded: $0) })] {
            try data.write(to: url)
            let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(try FileSHA256.hex(at: url), expected)
        }
        XCTAssertThrowsError(try FileSHA256.hex(at: root.appendingPathComponent("missing")))
    }

    func testImportModelRemovesDestinationOnChecksumFailure() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("model_registry_\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let registry = try ModelRegistry(baseDirectory: root, fileManager: fileManager)
        let source = root.appendingPathComponent("source.bin")
        try Data([0x01, 0x02, 0x03]).write(to: source)

        let metadata = WhisperModelInfo(
            id: "base-q5",
            language: "de",
            quantization: "q5",
            checksumSHA256: String(repeating: "0", count: 64),
            relativePath: "ggml-base-q5.bin"
        )

        XCTAssertThrowsError(try registry.importModel(from: source, metadata: metadata))

        let destination = root.appendingPathComponent("models/ggml-base-q5.bin")
        XCTAssertFalse(fileManager.fileExists(atPath: destination.path))
    }
}
#endif
