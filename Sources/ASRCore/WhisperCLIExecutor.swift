import Foundation
#if os(macOS)
import Darwin
#endif

enum WhisperCLIExecutor {
    private static let processExecutionQueue = DispatchQueue(
        label: "cortexa.asr.whisper-process",
        qos: .userInitiated,
        attributes: .concurrent)

    static func resolveCLIPath(explicitPath: URL?, modelPath: URL) -> URL? {
        #if os(macOS)
        if let explicitPath, FileManager.default.isExecutableFile(atPath: explicitPath.path) {
            return explicitPath
        }

        let installedRuntimeCLI = (try? BundledWhisperRuntimeInstaller.defaultInstallDirectory())?.appendingPathComponent("whisper-cli")
        let bundledRuntimeCLI = BundledWhisperRuntimeInstaller.bundledRuntimeDirectory()?.appendingPathComponent("whisper-cli")
        var candidates: [URL] = [installedRuntimeCLI, bundledRuntimeCLI].compactMap { $0 }

        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let envPath = environment["WHISPER_CLI_PATH"], FileManager.default.isExecutableFile(atPath: envPath) {
            return URL(fileURLWithPath: envPath)
        }

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.insert(contentsOf: [
            cwd.appendingPathComponent("third_party/whisper.cpp/build/bin/whisper-cli"),
            cwd.appendingPathComponent("artifacts/whisper/whisper-cli"),
            URL(fileURLWithPath: "/usr/local/bin/whisper-cli"),
            URL(fileURLWithPath: "/opt/homebrew/bin/whisper-cli"),
            modelPath.deletingLastPathComponent().appendingPathComponent("whisper-cli")
        ], at: 0)
        #endif

        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        #else
        _ = explicitPath
        _ = modelPath
        return nil
        #endif
    }

    static func run(
        cliPath: URL,
        modelPath: URL,
        inputWav: URL,
        languageHint: String?,
        initialPrompt: String?,
        translationMode: ASRTranslationMode,
        threads: Int,
        beamSize: Int,
        outputBase: URL,
        timeout: TimeInterval = 90,
        debugLog: ((String) -> Void)? = nil
    ) throws -> URL {
        try runControlled(
            cliPath: cliPath,
            modelPath: modelPath,
            inputWav: inputWav,
            languageHint: languageHint,
            initialPrompt: initialPrompt,
            translationMode: translationMode,
            threads: threads,
            beamSize: beamSize,
            outputBase: outputBase,
            timeout: timeout,
            debugLog: debugLog,
            cancellationControl: nil)
    }

    private static func runControlled(
        cliPath: URL,
        modelPath: URL,
        inputWav: URL,
        languageHint: String?,
        initialPrompt: String?,
        translationMode: ASRTranslationMode,
        threads: Int,
        beamSize: Int,
        outputBase: URL,
        timeout: TimeInterval = 90,
        debugLog: ((String) -> Void)? = nil,
        cancellationControl: ProcessCancellationControl?
    ) throws -> URL {
        #if os(macOS)
        let process = Process()
        process.executableURL = cliPath
        process.arguments = buildArguments(
            modelPath: modelPath,
            inputWav: inputWav,
            languageHint: languageHint,
            initialPrompt: initialPrompt,
            translationMode: translationMode,
            threads: threads,
            beamSize: beamSize,
            outputBase: outputBase
        )

        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = stdoutPipe
        let stderrReader = ProcessPipeReader(handle: stderrPipe.fileHandleForReading)
        let stdoutReader = ProcessPipeReader(handle: stdoutPipe.fileHandleForReading)

        let startedAt = Date()
        let terminationSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            terminationSemaphore.signal()
        }

        guard cancellationControl?.prepare(process: process, terminationSemaphore: terminationSemaphore) ?? true else {
            throw CancellationError()
        }
        try process.run()
        cancellationControl?.processDidStart()
        debugLog?(
            "whisper-cli.start pid=\(process.processIdentifier) cli=\(cliPath.lastPathComponent) model=\(modelPath.lastPathComponent) threads=\(threads) beam=\(beamSize) translation=\(translationMode.rawValue) timeout=\(Int(timeout))s"
        )

        if terminationSemaphore.wait(timeout: .now() + timeout) == .timedOut {
            debugLog?("whisper-cli.timeout pid=\(process.processIdentifier) after=\(Int(Date().timeIntervalSince(startedAt)))s")
            process.interrupt()

            if terminationSemaphore.wait(timeout: .now() + 2) == .timedOut {
                process.terminate()
            }

            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = terminationSemaphore.wait(timeout: .now() + 1)
            }

            throw NSError(
                domain: "WhisperCLIExecutor",
                code: 408,
                userInfo: [NSLocalizedDescriptionKey: "whisper-cli timed out after \(Int(timeout)) seconds"]
            )
        }

        let duration = String(format: "%.2f", Date().timeIntervalSince(startedAt))
        let stdoutData = stdoutReader.readData()
        let stderrData = stderrReader.readData()
        try cancellationControl?.throwIfCancelled()
        let stdoutText = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderrText = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus != 0 {
            debugLog?(
                "whisper-cli.exit pid=\(process.processIdentifier) status=\(process.terminationStatus) duration=\(duration)s stderr=\(truncatedLogText(stderrText))"
            )
            let errorText = stderrText.isEmpty ? "Unknown whisper-cli error" : stderrText
            throw NSError(
                domain: "WhisperCLIExecutor",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "whisper-cli failed: \(errorText)"]
            )
        }

        if !stderrText.isEmpty {
            debugLog?("whisper-cli.stderr pid=\(process.processIdentifier) text=\(truncatedLogText(stderrText))")
        }
        if !stdoutText.isEmpty {
            debugLog?("whisper-cli.stdout pid=\(process.processIdentifier) text=\(truncatedLogText(stdoutText))")
        }
        debugLog?(
            "whisper-cli.exit pid=\(process.processIdentifier) status=0 duration=\(duration)s output=\(outputBase.lastPathComponent).json"
        )

        return outputBase.appendingPathExtension("json")
        #else
        _ = cliPath
        _ = modelPath
        _ = inputWav
        _ = languageHint
        _ = initialPrompt
        _ = translationMode
        _ = threads
        _ = beamSize
        _ = outputBase
        _ = cancellationControl
        throw NSError(domain: "WhisperCLIExecutor", code: 9001, userInfo: [NSLocalizedDescriptionKey: "whisper-cli execution is only available on macOS"]) 
        #endif
    }

    static func runAsync(
        cliPath: URL,
        modelPath: URL,
        inputWav: URL,
        languageHint: String?,
        initialPrompt: String?,
        translationMode: ASRTranslationMode,
        threads: Int,
        beamSize: Int,
        outputBase: URL,
        timeout: TimeInterval,
        debugLog: ((String) -> Void)?
    ) async throws -> URL {
        let cancellationControl = ProcessCancellationControl()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                processExecutionQueue.async {
                    do {
                        let outputURL = try runControlled(
                            cliPath: cliPath,
                            modelPath: modelPath,
                            inputWav: inputWav,
                            languageHint: languageHint,
                            initialPrompt: initialPrompt,
                            translationMode: translationMode,
                            threads: threads,
                            beamSize: beamSize,
                            outputBase: outputBase,
                            timeout: timeout,
                            debugLog: debugLog,
                            cancellationControl: cancellationControl)
                        try cancellationControl.throwIfCancelled()
                        continuation.resume(returning: outputURL)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellationControl.cancel()
        }
    }

    static func buildArguments(
        modelPath: URL,
        inputWav: URL,
        languageHint: String?,
        initialPrompt: String?,
        translationMode: ASRTranslationMode,
        threads: Int,
        beamSize: Int,
        outputBase: URL
    ) -> [String] {
        var arguments: [String] = [
            "-m", modelPath.path,
            "-f", inputWav.path,
            "-oj",
            "-of", outputBase.path,
            "-t", String(max(1, threads)),
            "-bs", String(max(1, beamSize)),
            "-nt"
        ]

        if let languageHint, !languageHint.isEmpty {
            arguments += ["-l", languageHint]
        }

        if let sanitizedPrompt = sanitizePrompt(initialPrompt) {
            arguments += ["--prompt", sanitizedPrompt]
        }

        if translationMode == .toEnglish {
            arguments.append("-tr")
        }

        return arguments
    }

    private static func sanitizePrompt(_ prompt: String?) -> String? {
        guard let prompt else { return nil }

        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let collapsed = trimmed.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression
        )

        let limited = String(collapsed.prefix(500))
        return limited.isEmpty ? nil : limited
    }

    private static func truncatedLogText(_ text: String, maxLength: Int = 400) -> String {
        guard text.count > maxLength else { return text }
        return "\(text.prefix(maxLength))…"
    }
}

private final class ProcessCancellationControl: @unchecked Sendable {
    private static let terminationQueue = DispatchQueue(
        label: "cortexa.asr.whisper-process-termination",
        qos: .userInitiated,
        attributes: .concurrent)

    private let lock = NSLock()
    private var cancelled = false
    #if os(macOS)
    private var process: Process?
    private var terminationSemaphore: DispatchSemaphore?

    func prepare(process: Process, terminationSemaphore: DispatchSemaphore) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        self.process = process
        self.terminationSemaphore = terminationSemaphore
        return true
    }

    func processDidStart() {
        lock.lock()
        let shouldStop = cancelled
        let process = self.process
        lock.unlock()
        if shouldStop, let process, process.isRunning {
            process.interrupt()
        }
    }
    #endif

    func cancel() {
        lock.lock()
        cancelled = true
        #if os(macOS)
        let process = self.process
        let terminationSemaphore = self.terminationSemaphore
        #endif
        lock.unlock()

        #if os(macOS)
        guard let process, let terminationSemaphore else { return }
        if process.isRunning {
            process.interrupt()
        }
        Self.terminationQueue.async {
            guard terminationSemaphore.wait(timeout: .now() + 1) == .timedOut else { return }
            if process.isRunning {
                process.terminate()
            }
            guard terminationSemaphore.wait(timeout: .now() + 1) == .timedOut else { return }
            if process.isRunning {
                #if os(macOS)
                kill(process.processIdentifier, SIGKILL)
                #endif
                _ = terminationSemaphore.wait(timeout: .now() + 1)
            }
        }
        #endif
    }

    func throwIfCancelled() throws {
        lock.lock()
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { throw CancellationError() }
    }
}

#if os(macOS)
private final class ProcessPipeReader: @unchecked Sendable {
    private static let maximumCapturedBytes = 65_536
    private let lock = NSLock()
    private let completion = DispatchSemaphore(value: 0)
    private let handle: FileHandle
    private var data = Data()

    init(handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] readableHandle in
            self?.consumeAvailableData(from: readableHandle)
        }
    }

    func readData() -> Data {
        completion.wait()
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    private func consumeAvailableData(from handle: FileHandle) {
        let chunk = handle.availableData
        lock.lock()
        guard !chunk.isEmpty else {
            self.handle.readabilityHandler = nil
            lock.unlock()
            completion.signal()
            return
        }

        if chunk.count >= Self.maximumCapturedBytes {
            data = Data(chunk.suffix(Self.maximumCapturedBytes))
        } else {
            let overflow = max(0, data.count + chunk.count - Self.maximumCapturedBytes)
            if overflow > 0 {
                data.removeFirst(overflow)
            }
            data.append(chunk)
        }
        lock.unlock()
    }
}
#endif
