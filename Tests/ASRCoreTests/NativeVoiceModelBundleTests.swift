import CryptoKit
import XCTest
@testable import ASRCore

final class NativeVoiceModelBundleTests: XCTestCase {
    func testRemoteModelSourcesArePinnedToImmutableRevisions() {
        XCTAssertEqual(LocalVoiceModelCatalog.whisperModelRevision.count, 40)
        XCTAssertEqual(LocalVoiceModelCatalog.parakeetModelRevision.count, 40)
        XCTAssertFalse(LocalVoiceModelCatalog.whisperModelRevision.contains("main"))
        XCTAssertFalse(LocalVoiceModelCatalog.parakeetModelRevision.contains("main"))
    }

    func testPinnedManifestAndCapabilities() throws {
        for manifest in NativeVoiceModelBundle.all {
            XCTAssertEqual(manifest.revision.count, 40)
            XCTAssertGreaterThan(manifest.expectedBytes, 200_000_000)
            XCTAssertEqual(Set(manifest.files.map(\.path)).count, manifest.files.count)
            XCTAssertTrue(manifest.files.allSatisfy { !$0.path.contains("..") && !$0.path.hasPrefix("/") && $0.sha256.count == 64 })
            let descriptor = try XCTUnwrap(LocalVoiceModelCatalog.model(id: manifest.modelID))
            XCTAssertEqual(descriptor.expectedDownloadBytes, manifest.expectedBytes)
            XCTAssertTrue(descriptor.supportsLiveTranscription)
            XCTAssertFalse(descriptor.supportsTranslationToEnglish)
        }
        XCTAssertEqual(LocalVoiceModelCatalog.model(id: "fermion.phonon2")?.supportedLanguageCodes, ["en"])
        XCTAssertTrue(LocalVoiceModelCatalog.model(id: "moondream.parakeet-redux")!.supportedLanguageCodes!.contains("de"))
    }

    func testBundleRejectsMissingCorruptAndWrongSizedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data("valid".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let bundle = NativeVoiceModelBundle(modelID: "test", repository: "test", revision: "test", bundleName: "test", files: [NativeVoiceModelFile(path: "data", bytes: 5, sha256: digest)])
        XCTAssertThrowsError(try bundle.validate(at: directory))
        let file = directory.appendingPathComponent("data")
        try bytes.write(to: file)
        XCTAssertNoThrow(try bundle.validate(at: directory))
        try Data("wrong".utf8).write(to: file)
        XCTAssertThrowsError(try bundle.validate(at: directory))
        try Data("shorter".utf8).write(to: file)
        XCTAssertThrowsError(try bundle.validate(at: directory))
    }
}

final class VoiceModelArtifactProvenanceStoreTests: XCTestCase {
    func testProvenanceRoundTripsAndRejectsMismatchedModelIdentity() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let artifactURL = root.appendingPathComponent("ggml-small.bin")
        try Data("model".utf8).write(to: artifactURL)
        let provenance = VoiceModelArtifactProvenance(
            modelID: "whisper.small",
            runtimeID: "whisper.cpp",
            repository: LocalVoiceModelCatalog.whisperModelRepository,
            revision: LocalVoiceModelCatalog.whisperModelRevision,
            runtimeVersion: nil)

        try VoiceModelArtifactProvenanceStore.write(
            provenance,
            for: artifactURL,
            isDirectory: false,
            fileManager: fileManager)

        XCTAssertEqual(
            try VoiceModelArtifactProvenanceStore.read(
                for: "whisper.small",
                runtimeID: "whisper.cpp",
                artifactURL: artifactURL,
                isDirectory: false,
                fileManager: fileManager),
            provenance)
        XCTAssertNil(try VoiceModelArtifactProvenanceStore.read(
            for: "whisper.large",
            runtimeID: "whisper.cpp",
            artifactURL: artifactURL,
            isDirectory: false,
            fileManager: fileManager))
    }

    func testLegacyArtifactWithoutManifestHasUnknownProvenance() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let artifactURL = root.appendingPathComponent("ggml-small.bin")
        try Data("legacy model".utf8).write(to: artifactURL)

        XCTAssertNil(try VoiceModelArtifactProvenanceStore.read(
            for: "whisper.small",
            runtimeID: "whisper.cpp",
            artifactURL: artifactURL,
            isDirectory: false,
            fileManager: fileManager))
    }

    func testRemovingArtifactRemovesItsProvenanceSidecar() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let artifactURL = root.appendingPathComponent("ggml-small.bin")
        try Data("model".utf8).write(to: artifactURL)
        try VoiceModelArtifactProvenanceStore.write(
            VoiceModelArtifactProvenance(
                modelID: "whisper.small",
                runtimeID: "whisper.cpp",
                repository: LocalVoiceModelCatalog.whisperModelRepository,
                revision: LocalVoiceModelCatalog.whisperModelRevision,
                runtimeVersion: nil),
            for: artifactURL,
            isDirectory: false,
            fileManager: fileManager)

        try VoiceModelArtifactProvenanceStore.remove(
            for: artifactURL,
            isDirectory: false,
            fileManager: fileManager)

        XCTAssertFalse(fileManager.fileExists(
            atPath: root.appendingPathComponent("ggml-small.bin.provenance.json").path))
    }
}
