import ASRCore
import Foundation

enum VoiceModelCapabilityChoice: Equatable {
    case language(DictationLanguage)
    case translation(TranslationOutputMode)
    case liveText
    case quality(DictationPerformance)

    func requiredLanguage(current: DictationLanguage) -> DictationLanguage {
        if case .language(let language) = self { return language }
        return current
    }
}

struct VoiceModelCapabilityPolicy {
    func effectiveModel(
        for language: DictationLanguage,
        selectedModelID: String,
        overrides: [VoiceLanguageOverride],
        catalog: [VoiceModelDescriptor],
        installedFiles: Set<String>
    ) -> VoiceModelDescriptor? {
        if let selected = catalog.first(where: { $0.id == selectedModelID }),
            selected.runtime == .fluidAudio {
            return isInstalled(selected, files: installedFiles)
                && supports(language: language, model: selected) ? selected : nil
        }
        let overrideID = language == .auto ? nil : overrides.first {
            $0.languageCode == language.rawValue
        }?.modelID
        let candidateIDs = [overrideID, selectedModelID, LocalVoiceModelCatalog.defaultModelID]
            .compactMap { $0 }
        for id in candidateIDs {
            if let model = catalog.first(where: { $0.id == id }),
                isInstalled(model, files: installedFiles),
                supports(language: language, model: model) {
                return model
            }
        }
        return catalog.first {
            isInstalled($0, files: installedFiles) && supports(language: language, model: $0)
        }
    }

    func supports(
        _ choice: VoiceModelCapabilityChoice,
        currentLanguage: DictationLanguage,
        selectedModelID: String,
        overrides: [VoiceLanguageOverride],
        catalog: [VoiceModelDescriptor],
        installedFiles: Set<String>,
        selectableInstalledModelIDs: Set<String>,
        availableProviderIDs: Set<String>
    ) -> Bool {
        if case .language(let language) = choice {
            if language != .auto,
                let override = overrides.first(where: { $0.languageCode == language.rawValue }),
                let model = catalog.first(where: { $0.id == override.modelID }),
                selectableInstalledModelIDs.contains(model.id),
                availableProviderIDs.contains(model.providerID),
                supports(language: language, model: model) {
                return true
            }
            guard let selectedModel = catalog.first(where: { $0.id == selectedModelID }),
                selectableInstalledModelIDs.contains(selectedModel.id),
                availableProviderIDs.contains(selectedModel.providerID) else { return false }
            return supports(language: language, model: selectedModel)
        }

        guard let activeModel = effectiveModel(
            for: currentLanguage,
            selectedModelID: selectedModelID,
            overrides: overrides,
            catalog: catalog,
            installedFiles: installedFiles
        ) else { return false }
        return supports(choice, model: activeModel, currentLanguage: currentLanguage)
    }

    func isInstalled(_ model: VoiceModelDescriptor, files: Set<String>) -> Bool {
        model.localFileName.map { files.contains($0) } == true
    }

    func supports(
        _ choice: VoiceModelCapabilityChoice,
        model: VoiceModelDescriptor,
        currentLanguage: DictationLanguage
    ) -> Bool {
        let language = choice.requiredLanguage(current: currentLanguage)
        guard supports(language: language, model: model) else { return false }
        switch choice {
        case .language:
            return true
        case .translation(let mode):
            return mode == .original || model.supportsTranslationToEnglish
        case .liveText:
            return model.supportsLiveTranscription
        case .quality(let profile):
            return profile == .auto || model.supportsQualityProfile
        }
    }

    func supports(language: DictationLanguage, model: VoiceModelDescriptor) -> Bool {
        model.supports(languageCode: language.rawValue)
    }

    func languageOverridesAfterModelSelection(
        previousLanguage: DictationLanguage,
        selectedLanguage: DictationLanguage,
        hadOverride: Bool,
        selectedModel: VoiceModelDescriptor,
        currentOverrides: [VoiceLanguageOverride]
    ) -> [VoiceLanguageOverride]? {
        guard hadOverride,
            previousLanguage != .auto,
            previousLanguage == selectedLanguage else { return nil }

        let remainingOverrides = currentOverrides.filter {
            $0.languageCode != previousLanguage.rawValue
        }
        guard supports(language: selectedLanguage, model: selectedModel) else {
            return remainingOverrides
        }
        return remainingOverrides + [VoiceLanguageOverride(
            languageCode: selectedLanguage.rawValue,
            modelID: selectedModel.id
        )]
    }

    func languageOverridesAfterCapabilitySelection(
        choice: VoiceModelCapabilityChoice,
        currentLanguage: DictationLanguage,
        hadOverride: Bool,
        selectedModel: VoiceModelDescriptor,
        currentOverrides: [VoiceLanguageOverride]
    ) -> [VoiceLanguageOverride]? {
        let affectedLanguage = choice.requiredLanguage(current: currentLanguage)
        guard affectedLanguage != .auto else { return nil }

        let remainingOverrides = currentOverrides.filter {
            $0.languageCode != affectedLanguage.rawValue
        }
        if case .language = choice { return remainingOverrides }
        guard hadOverride else { return remainingOverrides }
        return remainingOverrides + [VoiceLanguageOverride(
            languageCode: affectedLanguage.rawValue,
            modelID: selectedModel.id
        )]
    }

    func incompatibleActiveChoices(
        model: VoiceModelDescriptor,
        proposedLanguage: DictationLanguage,
        translationOutput: TranslationOutputMode,
        streamingEnabled: Bool,
        performanceProfile: DictationPerformance
    ) -> [VoiceModelCapabilityChoice] {
        var choices: [VoiceModelCapabilityChoice] = [.language(proposedLanguage)]
        choices.append(contentsOf: activeChoices(
            translationOutput: translationOutput,
            streamingEnabled: streamingEnabled,
            performanceProfile: performanceProfile))
        return choices.filter {
            !supports($0, model: model, currentLanguage: proposedLanguage)
        }
    }

    func suggestedModelsPreservingActiveCapabilities(
        currentModel: VoiceModelDescriptor,
        currentLanguage: DictationLanguage,
        translationOutput: TranslationOutputMode,
        streamingEnabled: Bool,
        performanceProfile: DictationPerformance,
        catalog: [VoiceModelDescriptor],
        selectableInstalledModelIDs: Set<String>,
        installedFiles: Set<String>
    ) -> [VoiceModelDescriptor] {
        let suggestions = suggestedModels(
            preserving: activeChoices(
                translationOutput: translationOutput,
                streamingEnabled: streamingEnabled,
                performanceProfile: performanceProfile),
            currentModel: currentModel,
            currentLanguage: currentLanguage,
            catalog: catalog,
            installedFiles: installedFiles)
        let installedSuggestions = suggestions.filter {
            selectableInstalledModelIDs.contains($0.id)
        }
        return installedSuggestions.isEmpty ? suggestions : installedSuggestions
    }

    func suggestedModel(
        for choice: VoiceModelCapabilityChoice,
        currentModel: VoiceModelDescriptor,
        currentLanguage: DictationLanguage,
        catalog: [VoiceModelDescriptor],
        installedFiles: Set<String>
    ) -> VoiceModelDescriptor? {
        suggestedModels(
            for: choice,
            currentModel: currentModel,
            currentLanguage: currentLanguage,
            catalog: catalog,
            installedFiles: installedFiles
        ).first
    }

    func suggestedModels(
        for choice: VoiceModelCapabilityChoice,
        currentModel: VoiceModelDescriptor,
        currentLanguage: DictationLanguage,
        catalog: [VoiceModelDescriptor],
        installedFiles: Set<String>
    ) -> [VoiceModelDescriptor] {
        suggestedModels(
            preserving: [choice], currentModel: currentModel,
            currentLanguage: currentLanguage, catalog: catalog, installedFiles: installedFiles
        )
    }

    func suggestedModels(
        preserving choices: [VoiceModelCapabilityChoice],
        currentModel: VoiceModelDescriptor,
        currentLanguage: DictationLanguage,
        catalog: [VoiceModelDescriptor],
        installedFiles: Set<String>
    ) -> [VoiceModelDescriptor] {
        let eligible = catalog.enumerated().filter { _, model in
            model.id != currentModel.id
                && model.installState != .unavailable
                && supports(language: currentLanguage, model: model)
                && choices.allSatisfy {
                    supports($0, model: model, currentLanguage: currentLanguage)
                }
        }
        return eligible.sorted { left, right in
            let lhs = rank(left.element, index: left.offset, current: currentModel, installed: installedFiles)
            let rhs = rank(right.element, index: right.offset, current: currentModel, installed: installedFiles)
            return lhs.lexicographicallyPrecedes(rhs)
        }.map(\.element)
    }

    func bestInstalledSuggestion(
        for choice: VoiceModelCapabilityChoice,
        currentModel: VoiceModelDescriptor,
        currentLanguage: DictationLanguage,
        catalog: [VoiceModelDescriptor],
        installedFiles: Set<String>
    ) -> VoiceModelDescriptor? {
        suggestedModels(
            for: choice,
            currentModel: currentModel,
            currentLanguage: currentLanguage,
            catalog: catalog,
            installedFiles: installedFiles
        ).first { isInstalled($0, files: installedFiles) }
    }

    func supportedLanguages(for model: VoiceModelDescriptor) -> [DictationLanguage] {
        DictationLanguage.allCases.filter { supports(language: $0, model: model) }
    }

    func suggestedLanguage(
        for model: VoiceModelDescriptor,
        currentLanguage: DictationLanguage
    ) -> DictationLanguage? {
        let languages = supportedLanguages(for: model)
        if languages.contains(currentLanguage) { return currentLanguage }
        if let fixedLanguage = model.languageCode.flatMap(DictationLanguage.init(rawValue:)),
            languages.contains(fixedLanguage) {
            return fixedLanguage
        }
        if languages.contains(.auto) { return .auto }
        return languages.first
    }

    private func rank(
        _ model: VoiceModelDescriptor,
        index: Int,
        current: VoiceModelDescriptor,
        installed: Set<String>
    ) -> [Int] {
        let installedRank = model.localFileName.map { installed.contains($0) } == true ? 0 : 1
        let preferredRank = model.id == current.preferredCompatibleModelID ? 0 : 1
        let providerRank = model.providerID == current.providerID ? 0 : 1
        let distance = abs(model.speedScore - current.speedScore)
            + abs(model.accuracyScore - current.accuracyScore)
        return [installedRank, preferredRank, providerRank, distance, index]
    }

    private func activeChoices(
        translationOutput: TranslationOutputMode,
        streamingEnabled: Bool,
        performanceProfile: DictationPerformance
    ) -> [VoiceModelCapabilityChoice] {
        var choices: [VoiceModelCapabilityChoice] = []
        if translationOutput == .english { choices.append(.translation(.english)) }
        if streamingEnabled { choices.append(.liveText) }
        if performanceProfile != .auto { choices.append(.quality(performanceProfile)) }
        return choices
    }
}
