import ASRCore
import CapabilityCore
import SessionCore

struct SpeechRuntimeConfigurationResolution {
    let modelDescriptor: VoiceModelDescriptor
    let modelFileName: String
    let asrConfiguration: ASRConfig
}

struct SpeechRuntimeConfigurationResolver {
    private let capabilityProfiler: CapabilityProfiler

    init(capabilityProfiler: CapabilityProfiler) {
        self.capabilityProfiler = capabilityProfiler
    }

    func bootstrapConfiguration(modelID: String, threadCount: Int) -> ASRConfig {
        ASRConfig(
            languageHint: "de",
            initialPrompt: nil,
            translationMode: .original,
            modelID: modelID,
            latencyProfile: .streaming,
            threadCount: threadCount,
            beamSize: 1,
            chunkMilliseconds: 280)
    }

    func resolve(
        options: DictationStartOptions,
        runtimeMode: DictationMode,
        runtime: InstalledWhisperRuntime,
        availableModelFiles: Set<String>
    ) throws -> SpeechRuntimeConfigurationResolution {
        let modelDescriptor = selectedVoiceModelDescriptor(
            for: options,
            runtime: runtime,
            availableModelFiles: availableModelFiles)
        let modelFileName = modelDescriptor.localFileName ?? runtime.defaultModelFileName
        let enginePreset = selectEnginePreset(
            options: options,
            runtimeMode: runtimeMode)
        let latencyProfile = selectLatencyProfile(
            options: options,
            preset: enginePreset,
            runtimeMode: runtimeMode)
        let translationMode: ASRTranslationMode = modelDescriptor.supportsTranslationToEnglish
            ? options.translationOutput.asrTranslationMode
            : .original
        let asrConfiguration = ASRConfig(
            languageHint: options.language.asrHint,
            initialPrompt: options.asrInitialPrompt,
            translationMode: translationMode,
            modelID: modelDescriptor.id,
            maximumRecordingDurationSeconds: modelDescriptor.maximumRecordingDurationSeconds,
            latencyProfile: latencyProfile,
            threadCount: enginePreset.threadCount,
            beamSize: enginePreset.beamSize,
            chunkMilliseconds: enginePreset.chunkMilliseconds)
        return SpeechRuntimeConfigurationResolution(
            modelDescriptor: modelDescriptor,
            modelFileName: modelFileName,
            asrConfiguration: asrConfiguration)
    }

    func resolveManagedModel(
        options: DictationStartOptions,
        runtimeMode: DictationMode,
        expectedRuntime: VoiceModelRuntime
    ) throws -> SpeechRuntimeConfigurationResolution {
        guard let descriptor = LocalVoiceModelCatalog.model(
            id: options.selectedVoiceModelID,
            includeParakeet: true),
            descriptor.runtime == expectedRuntime,
            let modelFileName = descriptor.localFileName
        else {
            throw ASREngineError.modelNotLoaded
        }
        guard model(descriptor, supports: options.language) else {
            throw ASREngineError.backendUnavailable(
                "Choose a supported language or explicitly select another installed model.")
        }

        let configuration = ASRConfig(
            languageHint: options.language.asrHint,
            initialPrompt: nil,
            translationMode: .original,
            modelID: descriptor.id,
            latencyProfile: runtimeMode == .streaming ? .streaming : .quality)
        return SpeechRuntimeConfigurationResolution(
            modelDescriptor: descriptor,
            modelFileName: modelFileName,
            asrConfiguration: configuration)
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
        if language == .auto { return descriptor.supportsAutomaticLanguageDetection }
        if descriptor.languageCode == language.rawValue { return true }
        if let fixedCode = descriptor.languageCode, fixedCode != language.rawValue { return false }
        if let supportedLanguageCodes = descriptor.supportedLanguageCodes {
            return supportedLanguageCodes.contains(language.rawValue)
        }
        return descriptor.supportsLanguageSelection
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

enum SpeechRuntimeBootstrapPolicy {
    static func shouldPrepareWhisperRuntime(for runtime: VoiceModelRuntime?) -> Bool {
        switch runtime {
        case .fluidAudio, .nemoSpeech:
            return false
        case .whisperCpp, .unregistered, .unsupported, nil:
            return true
        }
    }
}
