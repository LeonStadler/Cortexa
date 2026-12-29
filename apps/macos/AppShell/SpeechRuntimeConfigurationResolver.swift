import ASRCore
import CapabilityCore
import SessionCore

struct SpeechRuntimeModelSelection: Equatable {
    let modelDescriptor: VoiceModelDescriptor
    let modelFileName: String
}

enum SpeechRuntimeConfigurationPolicy {
    case managed
    case whisperCLI
}

struct SpeechRuntimeConfigurationResolution {
    let modelSelection: SpeechRuntimeModelSelection
    let asrConfiguration: ASRConfig

    var modelDescriptor: VoiceModelDescriptor { modelSelection.modelDescriptor }
    var modelFileName: String { modelSelection.modelFileName }
}

struct SpeechRuntimeConfigurationResolver {
    private let capabilityProfiler: CapabilityProfiler

    init(capabilityProfiler: CapabilityProfiler) {
        self.capabilityProfiler = capabilityProfiler
    }

    func effectiveMode(
        requestedMode: DictationMode,
        model: VoiceModelDescriptor,
        accessibilityGranted: Bool
    ) -> DictationMode {
        guard accessibilityGranted, model.supportsLiveTranscription else {
            return .finalize
        }
        return requestedMode
    }

    func bootstrapConfiguration(modelID: String, threadCount: Int) -> ASRConfig {
        ASRConfig(
            languageHint: "de",
            initialPrompt: nil,
            translationMode: .original,
            modelID: modelID,
            latencyProfile: .streaming,
            whisperDecodingOptions: WhisperDecodingOptions(
                threadCount: threadCount,
                beamSize: 1,
                chunkMilliseconds: 280))
    }

    func resolve(
        options: DictationStartOptions,
        runtime: InstalledWhisperRuntime,
        availableModelFiles: Set<String>
    ) throws -> SpeechRuntimeModelSelection {
        let modelDescriptor = selectedVoiceModelDescriptor(
            for: options,
            runtime: runtime,
            availableModelFiles: availableModelFiles)
        let modelFileName = modelDescriptor.localFileName ?? runtime.defaultModelFileName
        return SpeechRuntimeModelSelection(
            modelDescriptor: modelDescriptor,
            modelFileName: modelFileName)
    }

    func resolveManagedModel(
        options: DictationStartOptions,
        expectedRuntime: VoiceModelRuntime,
        unavailableModelIDs: Set<String>
    ) throws -> SpeechRuntimeModelSelection {
        guard let descriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true),
            descriptor.runtime == expectedRuntime,
            let modelFileName = descriptor.localFileName
        else {
            throw ASREngineError.modelNotLoaded
        }
        guard !unavailableModelIDs.contains(descriptor.id) else {
            throw ASREngineError.backendUnavailable(
                "The selected speech model is being removed and no compatible fallback is available.")
        }
        guard model(descriptor, supports: options.language) else {
            throw ASREngineError.backendUnavailable(
                "Choose a supported language or explicitly select another installed model.")
        }
        return SpeechRuntimeModelSelection(
            modelDescriptor: descriptor,
            modelFileName: modelFileName)
    }

    func configure(
        selection: SpeechRuntimeModelSelection,
        options: DictationStartOptions,
        runtimeMode: DictationMode,
        policy: SpeechRuntimeConfigurationPolicy
    ) -> SpeechRuntimeConfigurationResolution {
        let asrConfiguration: ASRConfig
        switch policy {
        case .managed:
            asrConfiguration = managedConfiguration(
                selection: selection,
                options: options,
                runtimeMode: runtimeMode)
        case .whisperCLI:
            asrConfiguration = whisperCLIConfiguration(
                selection: selection,
                options: options,
                runtimeMode: runtimeMode)
        }
        return SpeechRuntimeConfigurationResolution(
            modelSelection: selection,
            asrConfiguration: asrConfiguration)
    }

    private func whisperCLIConfiguration(
        selection: SpeechRuntimeModelSelection,
        options: DictationStartOptions,
        runtimeMode: DictationMode
    ) -> ASRConfig {
        let modelDescriptor = selection.modelDescriptor
        let enginePreset = selectEnginePreset(
            options: options,
            runtimeMode: runtimeMode)
        let latencyProfile = selectLatencyProfile(
            options: options,
            preset: enginePreset,
            runtimeMode: runtimeMode)
        let effectiveOptions = SpeechRuntimeOptionProjection.resolve(
            for: modelDescriptor,
            translationOutput: options.translationOutput,
            initialPrompt: options.asrInitialPrompt)
        let asrConfiguration = ASRConfig(
            languageHint: options.language.asrHint,
            initialPrompt: effectiveOptions.initialPrompt,
            translationMode: effectiveOptions.translationMode,
            modelID: modelDescriptor.id,
            maximumRecordingDurationSeconds: modelDescriptor.maximumRecordingDurationSeconds,
            latencyProfile: latencyProfile,
            whisperDecodingOptions: WhisperDecodingOptions(
                threadCount: enginePreset.threadCount,
                beamSize: enginePreset.beamSize,
                chunkMilliseconds: enginePreset.chunkMilliseconds))
        return asrConfiguration
    }

    private func managedConfiguration(
        selection: SpeechRuntimeModelSelection,
        options: DictationStartOptions,
        runtimeMode: DictationMode
    ) -> ASRConfig {
        let descriptor = selection.modelDescriptor
        let effectiveOptions = SpeechRuntimeOptionProjection.resolve(
            for: descriptor,
            translationOutput: options.translationOutput,
            initialPrompt: options.asrInitialPrompt)
        let configuration = ASRConfig(
            languageHint: options.language.asrHint,
            initialPrompt: effectiveOptions.initialPrompt,
            translationMode: effectiveOptions.translationMode,
            modelID: descriptor.id,
            latencyProfile: runtimeMode == .streaming ? .streaming : .quality)
        return configuration
    }

    func makeStreamingCommitStabilizer(
        for options: DictationStartOptions,
        runtimeMode: DictationMode
    ) -> StreamingCommitStabilizer {
        let rewriteScope: StreamingRewriteScope
        switch options.liveRewriteScope {
        case .currentSentence:
            rewriteScope = .currentSentence
        case .currentSentenceAndPreviousSentence:
            rewriteScope = .recentContext
        case .currentSentenceAndTwoPreviousSentences:
            rewriteScope = .wideContext
        case .currentParagraph:
            rewriteScope = .currentParagraph
        }

        switch options.performance {
        case .fast:
            return StreamingCommitStabilizer(
                stabilityThreshold: 2,
                minimumCommitExtensionLength: 1,
                rewriteScope: rewriteScope)
        case .balanced:
            return StreamingCommitStabilizer(
                stabilityThreshold: 3,
                minimumCommitExtensionLength: 4,
                rewriteScope: rewriteScope)
        case .accurate:
            return StreamingCommitStabilizer(
                stabilityThreshold: 3,
                minimumCommitExtensionLength: 6,
                rewriteScope: rewriteScope)
        case .auto:
            let preset = selectEnginePreset(options: options, runtimeMode: runtimeMode)
            if preset.beamSize > 1 {
                return StreamingCommitStabilizer(
                    stabilityThreshold: 3,
                    minimumCommitExtensionLength: 4,
                    rewriteScope: rewriteScope)
            }
            return StreamingCommitStabilizer(
                stabilityThreshold: 2,
                minimumCommitExtensionLength: 2,
                rewriteScope: rewriteScope)
        }
    }

    func model(_ descriptor: VoiceModelDescriptor, supports language: DictationLanguage) -> Bool {
        descriptor.supports(languageCode: language.rawValue)
    }

    private func selectEnginePreset(
        options: DictationStartOptions,
        runtimeMode: DictationMode
    ) -> EnginePreset {
        let profile = capabilityProfiler.profile()
        let override: QualityOverride
        switch options.performance {
        case .auto:
            override = .auto
        case .fast:
            override = .fast
        case .balanced:
            override = .balanced
        case .accurate:
            override = .accurate
        }

        if runtimeMode == .streaming {
            return capabilityProfiler.streamingPreset(for: profile, override: override)
        }
        return capabilityProfiler.qualityPreset(for: profile, override: override)
    }

    private func selectLatencyProfile(
        options: DictationStartOptions,
        preset: EnginePreset,
        runtimeMode: DictationMode
    ) -> LatencyProfile {
        guard runtimeMode == .streaming else { return .quality }
        switch options.performance {
        case .fast:
            return .streaming
        case .balanced, .accurate:
            return .quality
        case .auto:
            return preset.beamSize > 1 ? .quality : .streaming
        }
    }

    private func selectedVoiceModelDescriptor(
        for options: DictationStartOptions,
        runtime: InstalledWhisperRuntime,
        availableModelFiles: Set<String>
    ) -> VoiceModelDescriptor {
        let includeParakeet = true
        let catalogModels = LocalVoiceModelCatalog.availableModels(includeParakeet: includeParakeet)
        let fallbackDescriptor = LocalVoiceModelCatalog.model(
            id: LocalVoiceModelCatalog.defaultModelID,
            includeParakeet: includeParakeet)
            ?? catalogModels.first
            ?? VoiceModelDescriptor(
                id: LocalVoiceModelCatalog.defaultModelID,
                providerID: VoiceProviderID.whisperCpp.rawValue,
                displayName: "Standard",
                languageCode: nil,
                languageScope: .all,
                supportsTranslationToEnglish: true,
                speedScore: 8,
                accuracyScore: 5,
                sizeLabel: LocalVoiceModelCatalog.formattedDownloadSize(
                    LocalVoiceModelCatalog.defaultModelExpectedBytes),
                installState: .requiredFirstRun,
                localFileName: runtime.defaultModelFileName,
                downloadIdentifier: "base")

        guard var resolvedDescriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: includeParakeet)
        else {
            return fallbackDescriptor
        }

        if !model(resolvedDescriptor, supports: options.language) {
            let compatibleOverride = catalogModels.first {
                $0.providerID == resolvedDescriptor.providerID
                    && $0.id != resolvedDescriptor.id
                    && model($0, supports: options.language)
                    && modelFileExists($0, availableModelFiles: availableModelFiles)
            }
            resolvedDescriptor = compatibleOverride ?? fallbackDescriptor
        }

        if modelFileExists(resolvedDescriptor, availableModelFiles: availableModelFiles) {
            return resolvedDescriptor
        }
        if modelFileExists(fallbackDescriptor, availableModelFiles: availableModelFiles) {
            return fallbackDescriptor
        }
        if let installedCatalogDescriptor = catalogModels.first(where: {
            modelFileExists($0, availableModelFiles: availableModelFiles)
        }) {
            return installedCatalogDescriptor
        }
        return fallbackDescriptor
    }

    private func modelFileExists(
        _ descriptor: VoiceModelDescriptor,
        availableModelFiles: Set<String>
    ) -> Bool {
        guard let localFileName = descriptor.localFileName else { return false }
        return availableModelFiles.contains(localFileName)
    }
}

struct EffectiveSpeechRuntimeOptions: Equatable {
    let initialPrompt: String?
    let translationMode: ASRTranslationMode
}

enum SpeechRuntimeOptionProjection {
    static func resolve(
        for descriptor: VoiceModelDescriptor,
        translationOutput: TranslationOutputMode,
        initialPrompt: String?
    ) -> EffectiveSpeechRuntimeOptions {
        let translationMode: ASRTranslationMode
        if descriptor.supportsTranslationToEnglish, translationOutput == .english {
            translationMode = .toEnglish
        } else {
            translationMode = .original
        }
        return EffectiveSpeechRuntimeOptions(
            initialPrompt: descriptor.supportsInitialPrompt ? initialPrompt : nil,
            translationMode: translationMode)
    }
}

enum SpeechRuntimeBootstrapPolicy {
    static func shouldPrepareWhisperRuntime(for runtime: VoiceModelRuntime?) -> Bool {
        switch runtime {
        case .fluidAudio, .nemoSpeech:
            return false
        case .whisperCpp, nil:
            return true
        case .unregistered, .unsupported:
            return false
        }
    }
}
