#if canImport(XCTest)
import Foundation
import XCTest
@testable import ASRCore

final class WhisperCLIExecutorTests: XCTestCase {
    func testBuildArgumentsUseBeamSizeFlag() {
        let arguments = WhisperCLIExecutor.buildArguments(
            modelPath: URL(fileURLWithPath: "/tmp/model.bin"),
            inputWav: URL(fileURLWithPath: "/tmp/input.wav"),
            languageHint: "de",
            initialPrompt: nil,
            translationMode: .original,
            threads: 4,
            beamSize: 5,
            outputBase: URL(fileURLWithPath: "/tmp/result")
        )

        XCTAssertTrue(arguments.contains("-bs"))
        XCTAssertFalse(arguments.contains("-b"))
        XCTAssertTrue(arguments.contains("de"))
    }

    func testBuildArgumentsUseAutoLanguageAndTranslationFlagWhenRequested() {
        let arguments = WhisperCLIExecutor.buildArguments(
            modelPath: URL(fileURLWithPath: "/tmp/model.bin"),
            inputWav: URL(fileURLWithPath: "/tmp/input.wav"),
            languageHint: "auto",
            initialPrompt: nil,
            translationMode: .toEnglish,
            threads: 4,
            beamSize: 2,
            outputBase: URL(fileURLWithPath: "/tmp/result")
        )

        XCTAssertTrue(arguments.contains("-l"))
        XCTAssertTrue(arguments.contains("auto"))
        XCTAssertTrue(arguments.contains("-tr"))
    }

    func testBuildArgumentsAddsPromptWhenProvided() {
        let arguments = WhisperCLIExecutor.buildArguments(
            modelPath: URL(fileURLWithPath: "/tmp/model.bin"),
            inputWav: URL(fileURLWithPath: "/tmp/input.wav"),
            languageHint: "de",
            initialPrompt: "ProductName ACMEClient",
            translationMode: .original,
            threads: 2,
            beamSize: 3,
            outputBase: URL(fileURLWithPath: "/tmp/result")
        )

        guard let promptFlagIndex = arguments.firstIndex(of: "--prompt") else {
            return XCTFail("Expected --prompt flag to be present")
        }
        XCTAssertLessThan(promptFlagIndex, arguments.count - 1)
        XCTAssertEqual(arguments[promptFlagIndex + 1], "ProductName ACMEClient")
    }

    func testBuildArgumentsSkipsPromptWhenOnlyWhitespace() {
        let arguments = WhisperCLIExecutor.buildArguments(
            modelPath: URL(fileURLWithPath: "/tmp/model.bin"),
            inputWav: URL(fileURLWithPath: "/tmp/input.wav"),
            languageHint: "de",
            initialPrompt: "  \n\t   ",
            translationMode: .original,
            threads: 2,
            beamSize: 3,
            outputBase: URL(fileURLWithPath: "/tmp/result")
        )

        XCTAssertFalse(arguments.contains("--prompt"))
    }

    func testBuildArgumentsSanitizesAndTruncatesPrompt() {
        let rawPrompt = "  Kunde:\n\tACME    GmbH   \(String(repeating: "x", count: 700))   "
        let arguments = WhisperCLIExecutor.buildArguments(
            modelPath: URL(fileURLWithPath: "/tmp/model.bin"),
            inputWav: URL(fileURLWithPath: "/tmp/input.wav"),
            languageHint: "de",
            initialPrompt: rawPrompt,
            translationMode: .original,
            threads: 2,
            beamSize: 3,
            outputBase: URL(fileURLWithPath: "/tmp/result")
        )

        guard let promptFlagIndex = arguments.firstIndex(of: "--prompt") else {
            return XCTFail("Expected --prompt flag to be present")
        }

        let sanitizedPrompt = arguments[promptFlagIndex + 1]
        XCTAssertEqual(sanitizedPrompt.count, 500)
        XCTAssertFalse(sanitizedPrompt.hasPrefix(" "))
        XCTAssertFalse(sanitizedPrompt.hasSuffix(" "))
        XCTAssertFalse(sanitizedPrompt.contains("\n"))
        XCTAssertFalse(sanitizedPrompt.contains("\t"))
        XCTAssertFalse(sanitizedPrompt.contains("  "))
        XCTAssertTrue(sanitizedPrompt.hasPrefix("Kunde: ACME GmbH "))
    }

    func testResolveCLIPathPrefersExplicitExecutablePath() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("whisper_cli_explicit_test_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let explicitCLI = root.appendingPathComponent("custom-whisper-cli")
        try Data("#!/bin/sh\necho test\n".utf8).write(to: explicitCLI)

        #if os(macOS)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: explicitCLI.path)
        #endif

        let modelPath = root.appendingPathComponent("model.bin")
        try Data([0x01]).write(to: modelPath)

        let resolved = WhisperCLIExecutor.resolveCLIPath(explicitPath: explicitCLI, modelPath: modelPath)

        XCTAssertEqual(resolved, explicitCLI)
    }

    func testRunAsyncDiscardsLargeStandardOutputAndErrorWithoutBlocking() async throws {
        #if os(macOS)
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whisper_cli_pipe_drain_\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let cli = root.appendingPathComponent("noisy-cli")
        try Data("#!/bin/sh\nhead -c 131072 /dev/zero\nhead -c 131072 /dev/zero >&2\n".utf8)
            .write(to: cli)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cli.path)

        let resultURL = try await WhisperCLIExecutor.runAsync(
            cliPath: cli,
            modelPath: root.appendingPathComponent("model.bin"),
            inputWav: root.appendingPathComponent("input.wav"),
            languageHint: "en",
            initialPrompt: nil,
            translationMode: .original,
            threads: 1,
            beamSize: 1,
            outputBase: root.appendingPathComponent("result"),
            timeout: 3,
            debugLog: nil)

        XCTAssertEqual(resultURL, root.appendingPathComponent("result.json"))
        #endif
    }

    func testRunAsyncCancellationTerminatesWhisperProcessAndResumesOnce() async throws {
        #if os(macOS)
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whisper_cli_cancel_\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let marker = root.appendingPathComponent("started")
        let cli = root.appendingPathComponent("long-running-cli")
        try Data("#!/bin/sh\ntrap '' INT TERM\necho started > '\(marker.path)'\nexec /bin/sleep 30\n".utf8)
            .write(to: cli)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: cli.path)

        let execution = Task {
            try await WhisperCLIExecutor.runAsync(
                cliPath: cli,
                modelPath: root.appendingPathComponent("model.bin"),
                inputWav: root.appendingPathComponent("input.wav"),
                languageHint: "en",
                initialPrompt: nil,
                translationMode: .original,
                threads: 1,
                beamSize: 1,
                outputBase: root.appendingPathComponent("result"),
                timeout: 30,
                debugLog: nil)
        }

        let startupDeadline = Date().addingTimeInterval(3)
        while !fileManager.fileExists(atPath: marker.path), Date() < startupDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(fileManager.fileExists(atPath: marker.path), "The fake Whisper process should start before cancellation.")

        let cancellationStartedAt = Date()
        execution.cancel()
        do {
            _ = try await execution.value
            XCTFail("A canceled Whisper process must not return success.")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(cancellationStartedAt), 4)
        }
        #endif
    }
}
#endif
