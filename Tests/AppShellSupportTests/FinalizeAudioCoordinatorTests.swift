import ASRCore
import AudioCore
import DictationOrchestrationCore
import Foundation
import JobPersistence
import XCTest
@testable import AppShellSupport

final class FinalizeAudioCoordinatorTests: XCTestCase {
    func testConcurrentAudioAppendAndFlushPreservesEverySample() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sampleCount = 128
        let durableJobs = fixture.durableJobs
        let sessionID = fixture.sessionID

        try await withThrowingTaskGroup(of: Void.self) { group in
            for sampleIndex in 0..<sampleCount {
                group.addTask {
                    try durableJobs.appendAudio(
                        sessionID: sessionID,
                        samples: [Float(sampleIndex)])
                    try durableJobs.flushAudioJournalBuffer()
                }
            }
            try await group.waitForAll()
        }

        try await fixture.durableJobs.finishAudioJournal()

        let activeJob = try XCTUnwrap(fixture.durableJobs.activeJobIdentity)
        let attempt = try fixture.repository.attempt(id: activeJob.attemptID)
        XCTAssertEqual(attempt.checkpointOffset, Int64(sampleCount + 3))
    }

    func testPersistsAudioReadyBeforeASRAndRawCheckpointBeforeReturning() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let engine = FinalizeAudioTestEngine()
        engine.beforeTranscription = {
            let attempt = try fixture.repository.attempt(id: fixture.attemptID)
            XCTAssertEqual(attempt.checkpointStage, DictationProcessingCheckpointStage.audioReady.rawValue)
            XCTAssertEqual(attempt.state, .running)
        }
        let coordinator = makeCoordinator(
            fixture: fixture,
            engine: engine,
            sessionValidator: { sessionID in
                XCTAssertEqual(sessionID, fixture.sessionID)
            })

        let finalized = try await coordinator.finalize(sessionID: fixture.sessionID)

        XCTAssertEqual(finalized, FinalizedDictationTranscript(text: "raw ASR text", languageCode: "de-at"))
        let attempt = try fixture.repository.attempt(id: fixture.attemptID)
        XCTAssertEqual(attempt.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)
        XCTAssertEqual(attempt.asrTranscript, "raw ASR text")
        XCTAssertEqual(attempt.recognizedLanguageCode, "de-at")
        XCTAssertEqual(try fixture.repository.job(id: fixture.jobID).state, .processing)
        XCTAssertTrue(engine.didTranscribeFile)
    }

    func testStaleSessionDoesNotPersistTranscriptionCheckpoint() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let engine = FinalizeAudioTestEngine()
        let active = FinalizeAudioTestFlag(true)
        engine.beforeTranscription = { active.set(false) }
        let coordinator = makeCoordinator(
            fixture: fixture,
            engine: engine,
            sessionValidator: { sessionID in
                XCTAssertEqual(sessionID, fixture.sessionID)
                guard active.value else { throw CancellationError() }
            })

        do {
            _ = try await coordinator.finalize(sessionID: fixture.sessionID)
            XCTFail("A superseded session must not persist the ASR checkpoint.")
        } catch is CancellationError {
        }

        let attempt = try fixture.repository.attempt(id: fixture.attemptID)
        XCTAssertNil(attempt.asrTranscript)
        XCTAssertNotEqual(attempt.checkpointStage, DictationProcessingCheckpointStage.asrComplete.rawValue)
        XCTAssertEqual(try fixture.repository.job(id: fixture.jobID).state, .processing)
    }

    private func makeCoordinator(
        fixture: Fixture,
        engine: FinalizeAudioTestEngine,
        sessionValidator: @escaping FinalizeAudioCoordinator.SessionValidator
    ) -> FinalizeAudioCoordinator {
        FinalizeAudioCoordinator(
            jobStore: fixture.durableJobs,
            audioArtifacts: fixture.durableJobs.audioJournalArtifactStore,
            sessionEngineProvider: { _ in engine },
            transcriptionService: JournalFinalTranscriptionService(),
            asrConfigurationProvider: {
                ASRConfig(languageHint: "de", modelID: "test-model", latencyProfile: .quality)
            },
            languageFallbackProvider: { "de" },
            sessionValidator: sessionValidator,
            diagnosticPublisher: { _ in XCTFail("Temporary audio cleanup should not fail.") })
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("finalize-audio-(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audioDirectory = AppShellStoragePaths.audioJournalDirectoryURL(rootDirectory: root)
        let repositoryProvider = SQLiteDictationJobRepositoryProvider(
            databaseURL: AppShellStoragePaths.dictationJobsDatabaseURL(rootDirectory: root))
        let audioArtifacts = AudioJournalArtifactStore(directoryURL: audioDirectory)
        let historyFileURL = AppShellStoragePaths.historyStorageURL(rootDirectory: root)
        let maintenanceStore = SQLiteDictationJobMaintenanceStore(
            repositoryProvider: repositoryProvider,
            audioArtifacts: audioArtifacts,
            historyFileURL: historyFileURL)
        let durableJobs = DurableDictationJobCoordinator(
            repositoryProvider: repositoryProvider,
            maintenanceStore: maintenanceStore,
            audioJournalArtifactStore: audioArtifacts,
            audioProcessingQueue: AudioProcessingQueue(
                label: "cortexa.test.finalize-audio",
                qos: .userInitiated))
        let sessionID = UUID()
        let jobID = try durableJobs.begin(
            configuration: makeConfigurationSnapshot(),
            runtimeMode: .finalize,
            sessionID: sessionID,
            onFailure: { error, _, _ in XCTFail("Audio journal failed: \(error.localizedDescription)") })
        try durableJobs.appendAudio(sessionID: sessionID, samples: [0.25, -0.5, 0.75])
        let job = try XCTUnwrap(durableJobs.activeJobIdentity)
        return Fixture(
            root: root,
            durableJobs: durableJobs,
            repository: try repositoryProvider.openRepository(),
            sessionID: sessionID,
            jobID: jobID,
            attemptID: job.attemptID)
    }

    private func makeConfigurationSnapshot() -> DictationConfigurationSnapshot {
        DictationConfigurationSnapshot(
            snapshotSchemaVersion: 1,
            pipelineVersion: 1,
            modelProviderID: VoiceProviderID.whisperCpp.rawValue,
            modelID: LocalVoiceModelCatalog.defaultModelID,
            modelRevision: nil,
            languageCode: "de",
            translationEnabled: false,
            preprocessingVersion: 1,
            audioProcessing: SnapshotAudioProcessingOptions(
                inputLevelCompensationEnabled: false,
                silenceRemovalEnabled: false,
                dynamicNormalizationEnabled: false,
                noiseSuppressionLevel: 0),
            asrOptions: SnapshotASROptions(
                effectiveLatencyProfile: "quality",
                effectiveThreadCount: 4,
                effectiveBeamSize: 1,
                effectiveChunkMilliseconds: 500,
                maximumRecordingDurationSeconds: nil),
            aiProviderID: nil,
            aiModelID: nil,
            snippetRules: [],
            dictionaryTerms: [],
            aiOptions: SnapshotAIOptions(
                enabled: false,
                applyDuringLiveInsertion: false,
                applyToFinalResult: false,
                revisionGoal: "cleanup",
                formattingMode: "asSpoken",
                writingStyle: "none",
                salutation: "none",
                cleanupEnabled: false,
                cleanupIntensity: 0,
                toneAdjustmentEnabled: false,
                salutationAdjustmentEnabled: false,
                formatAdaptationEnabled: false),
            asrPrompt: nil)
    }

    private struct Fixture {
        let root: URL
        let durableJobs: DurableDictationJobCoordinator
        let repository: any DictationJobRepository
        let sessionID: UUID
        let jobID: UUID
        let attemptID: UUID
    }
}

private final class FinalizeAudioTestEngine: SpeechRecognitionEngine, @unchecked Sendable {
    var onFailure: ((Error) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onPartial: ((PartialTranscript) -> Void)?
    var onFinalSegment: ((FinalSegment) -> Void)?
    private(set) var didTranscribeFile = false
    var beforeTranscription: (() throws -> Void)?

    func prepare(modelAt path: URL, config: ASRConfig) async throws {}
    func startStreaming() throws {}
    func startStreamingForFileTranscription() throws {}
    func pushAudioPCM16kMono(_ buffer: UnsafePointer<Float>, frameCount: Int) throws {}
    func finishStreamingForFileTranscription() async throws {}
    func stopStreaming() async throws -> FinalTranscript {
        FinalTranscript(text: "", segments: [], language: nil)
    }
    func resetStreaming() {}
    func cancelStreaming() {}
    func cancelStreamingAndWait() async { cancelStreaming() }
    func releaseResources() {}
    func transcribeFile(url: URL) async throws -> FinalTranscript {
        try beforeTranscription?()
        didTranscribeFile = true
        return FinalTranscript(text: "raw ASR text", segments: [], language: "de-AT")
    }
    func transcribeFile(url: URL, configuration: ASRConfig) async throws -> FinalTranscript {
        try await transcribeFile(url: url)
    }
}

private final class FinalizeAudioTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Bool

    init(_ value: Bool) {
        storedValue = value
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Bool) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}
