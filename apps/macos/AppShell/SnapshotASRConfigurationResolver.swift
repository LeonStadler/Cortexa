import ASRCore
import JobPersistence

struct SnapshotASRConfigurationResolver {
    func resolve(
        snapshot: DictationConfigurationSnapshot,
        modelDescriptor: VoiceModelDescriptor
    ) throws -> ASRConfig {
        guard (1...4).contains(snapshot.snapshotSchemaVersion) else {
            throw JobPersistenceError.invalidData(
                "Der gespeicherte Konfigurationssnapshot verwendet eine nicht unterstützte Version (\(snapshot.snapshotSchemaVersion)).")
        }
        guard let latency = LatencyProfile(rawValue: snapshot.asrOptions.effectiveLatencyProfile) else {
            throw JobPersistenceError.invalidData("Das gespeicherte Latenzprofil ist ungültig.")
        }
        let whisperOptions: SnapshotWhisperDecodingOptions?
        if modelDescriptor.runtime == .whisperCpp {
            if snapshot.snapshotSchemaVersion >= 4 {
                guard let persistedOptions = snapshot.asrOptions.whisperDecodingOptions else {
                    throw JobPersistenceError.invalidData(
                        "Der gespeicherte Whisper-Konfigurationssnapshot enthält keine Decoderoptionen.")
                }
                whisperOptions = persistedOptions
            } else {
                whisperOptions = nil
            }
        } else {
            whisperOptions = nil
        }
        let isLegacySnapshot = snapshot.snapshotSchemaVersion < 4
        let legacyOptions = isLegacySnapshot && modelDescriptor.runtime == .whisperCpp
            ? WhisperDecodingOptions(
                threadCount: snapshot.asrOptions.effectiveThreadCount,
                beamSize: snapshot.asrOptions.effectiveBeamSize,
                chunkMilliseconds: snapshot.asrOptions.effectiveChunkMilliseconds)
            : nil
        let runtimeOptions = whisperOptions.map {
            WhisperDecodingOptions(
                threadCount: $0.threadCount,
                beamSize: $0.beamSize,
                chunkMilliseconds: $0.chunkMilliseconds)
        } ?? legacyOptions
        return ASRConfig(
            languageHint: snapshot.languageCode == "auto" ? nil : snapshot.languageCode,
            initialPrompt: snapshot.asrPrompt,
            translationMode: snapshot.translationEnabled ? .toEnglish : .original,
            modelID: modelDescriptor.id,
            maximumRecordingDurationSeconds: snapshot.asrOptions.maximumRecordingDurationSeconds,
            latencyProfile: latency,
            whisperDecodingOptions: runtimeOptions)
    }
}
