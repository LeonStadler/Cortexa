#if canImport(XCTest)
import AIProcessingCore
import ASRCore
import AppKit
import AudioCore
import Foundation
import SnippetCore
import XCTest
@testable import AppShellSupport

final class AppShellTestPermissionController: PermissionControlling {
    var microphoneStatusValue: PermissionStatus = .granted
    var accessibilityStatusValue: PermissionStatus = .granted

    func microphoneStatus() -> PermissionStatus {
        microphoneStatusValue
    }

    func accessibilityStatus() -> PermissionStatus {
        accessibilityStatusValue
    }
}

final class AppShellTestDictationRuntime: DictationRuntimeControlling, DictationJobPersistenceControlling, DictationReprocessingControlling, @unchecked Sendable {
    func bindFocusedTarget() {}
    var isSessionRunning = false
    var onStatus: ((DictationRuntimeStatus) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onDebugEvent: ((String) -> Void)?
    var onTranscript: ((String) -> Void)?
    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)?
    var onSessionActivityChanged: ((Bool) -> Void)?
    var onPermissionInteractionFinished: (() -> Void)?

    private(set) var prepareRuntimeCallCount = 0
    private(set) var setVoiceModelActiveDurationCalls: [VoiceModelActiveDuration] = []
    private(set) var startCalls: [DictationStartOptions] = []
    private(set) var toggleCalls: [DictationStartOptions] = []
    private(set) var cancelCallCount = 0
    private(set) var reprocessDictationIDs: [UUID] = []
    private(set) var openMicrophoneSettingsCallCount = 0
    private(set) var openAccessibilitySettingsCallCount = 0
    private(set) var promptAccessibilityTrustCallCount = 0
    private(set) var aiProcessingServiceCount = 0

    func beginModelRemoval(modelID: String) throws -> SpeechModelRemovalLease {
        SpeechModelRemovalLease(modelID: modelID, token: UUID())
    }
    func endModelRemoval(_ lease: SpeechModelRemovalLease) {}
    func deleteHistoryJob(id: UUID) throws {}
    func markOrphanedJobsInterrupted() throws -> [UUID] { [] }
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] { [] }
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] { [] }
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int { 0 }
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {}
    func cleanupPendingJobDeletions() throws -> [UUID] { [] }
    func cleanupOrphanedAudioArtifacts() throws -> Int { 0 }
    func reprocessDictation(jobID: UUID) async throws { reprocessDictationIDs.append(jobID) }
    func finishDictationAndPrepareForTermination() async {}
    func saveDictationAndPrepareForTermination() async { await cancel() }
    func prepareRuntime() {
        prepareRuntimeCallCount += 1
    }

    func prepareRuntimeIfModelAvailable() {
        prepareRuntimeCallCount += 1
    }

    func setVoiceModelActiveDuration(_ duration: VoiceModelActiveDuration) {
        setVoiceModelActiveDurationCalls.append(duration)
    }

    func toggle(options: DictationStartOptions) async {
        toggleCalls.append(options)
    }

    func cancel() async {
        cancelCallCount += 1
    }

    func start(options: DictationStartOptions) async {
        startCalls.append(options)
    }

    func openMicrophoneSettings() {
        openMicrophoneSettingsCallCount += 1
    }

    func openAccessibilitySettings() {
        openAccessibilitySettingsCallCount += 1
    }

    func promptAccessibilityTrustFromUser() {
        promptAccessibilityTrustCallCount += 1
    }

    func setAIProcessingService(_ service: AIProcessingService) {
        aiProcessingServiceCount += 1
    }

    func emitSessionActivityChanged(_ isActive: Bool) {
        isSessionRunning = isActive
        onSessionActivityChanged?(isActive)
    }

    func emitFinalTranscript(_ event: FinalTranscriptEvent) {
        onFinalTranscript?(event)
    }
}

final class AppShellTestDictationJobPersistence: DictationJobPersistenceControlling, @unchecked Sendable {
    var recoverableDictations: [RecoverableDictationSummary] = []
    var recoverableDictationsLoadError: Error?
    private(set) var deleteCalls: [UUID] = []
    private(set) var loadRecoverableCallCount = 0

    func deleteHistoryJob(id: UUID) throws {
        deleteCalls.append(id)
    }

    func markOrphanedJobsInterrupted() throws -> [UUID] { [] }

    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        loadRecoverableCallCount += 1
        if let recoverableDictationsLoadError {
            throw recoverableDictationsLoadError
        }
        return recoverableDictations
    }

    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] { [] }
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int { entries.count }
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {}
    func cleanupPendingJobDeletions() throws -> [UUID] { [] }
    func cleanupOrphanedAudioArtifacts() throws -> Int { 0 }

}

final class AppShellTestDictationReprocessor: DictationReprocessingControlling, @unchecked Sendable {
    private(set) var reprocessCalls: [UUID] = []

    func reprocessDictation(jobID: UUID) async throws {
        reprocessCalls.append(jobID)
    }
}

enum AppShellTestHistoryStoreError: Error {
    case loadFailed
    case deleteFailed
    case importFailed
}

final class AppShellTestHistoryStore: TranscriptHistoryStoring, @unchecked Sendable {
    var loadResult: [TranscriptHistoryEntry]
    var loadError: Error?
    var retireError: Error?
    private(set) var retiredLegacyHistoryCallCount = 0
    private(set) var exportedSnapshots: [(entries: [TranscriptHistoryEntry], destinationURL: URL)] = []

    init(loadResult: [TranscriptHistoryEntry]) {
        self.loadResult = loadResult
    }

    func load() throws -> [TranscriptHistoryEntry] {
        if let loadError {
            throw loadError
        }
        return loadResult
    }

    func retireLegacyHistory() throws {
        if let retireError { throw retireError }
        retiredLegacyHistoryCallCount += 1
    }

    func exportText(entries: [TranscriptHistoryEntry], to destinationURL: URL) throws {
        exportedSnapshots.append((entries: entries, destinationURL: destinationURL))
        let output = entries
            .reversed()
            .map { "[\($0.mode)] [\($0.languageCode)] \($0.text)" }
            .joined(separator: "\n")
        try output.write(to: destinationURL, atomically: true, encoding: .utf8)
    }
}

final class AppShellTestSecretStore: AIRemoteProviderSecretStoring, @unchecked Sendable {
    var keys: [String: String] = [:]
    var saveError: Error?
    private(set) var saveCalls: [(providerID: String, key: String)] = []
    private(set) var removeCalls: [String] = []
    private(set) var loadCalls: [String] = []

    func hasAPIKey(providerID: String) -> Bool {
        guard let key = keys[providerID] else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveAPIKey(_ key: String, providerID: String) throws {
        if let saveError {
            throw saveError
        }
        keys[providerID] = key
        saveCalls.append((providerID: providerID, key: key))
    }

    func loadAPIKey(providerID: String) -> String? {
        loadCalls.append(providerID)
        return keys[providerID]
    }

    func removeAPIKey(providerID: String) {
        keys.removeValue(forKey: providerID)
        removeCalls.append(providerID)
    }
}

final class AppShellTestAuditLogger: AuditLogging {
    let fileURL: URL
    private(set) var appendedLines: [String] = []
    private(set) var exportCalls: [URL] = []
    var exportError: Error?

    init(fileURL: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) {
        self.fileURL = fileURL
    }

    func append(_ line: String) {
        appendedLines.append(line)
    }

    func export(to destinationURL: URL) throws {
        if let exportError {
            throw exportError
        }
        exportCalls.append(destinationURL)
    }
}
#endif
