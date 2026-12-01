import ASRCore
import AppKit
import Foundation

struct VoiceModelCapabilityPromptPresenter {
    func presentModelSelection(
        _ request: VoiceModelSelectionPromptRequest
    ) -> VoiceModelSelectionPromptResponse {
        let alert = NSAlert()
        alert.messageText = request.language.text(
            "Modell und Einstellungen anpassen",
            "Adjust model settings")
        alert.informativeText = modelSelectionMessage(request)

        let languagePopup: NSPopUpButton?
        if request.languages.contains(request.originalLanguage) {
            languagePopup = nil
        } else {
            languagePopup = makeLanguagePopup(
                languages: request.languages,
                selected: request.suggestedLanguage,
                language: request.language)
        }

        let alternatives = languagePopup == nil ? request.alternatives : []
        let alternativePopup = alternatives.isEmpty
            ? nil
            : makeModelPopup(alternatives, language: request.language)
        if !request.conflicts.isEmpty || languagePopup != nil || alternativePopup != nil {
            alert.accessoryView = makeModelSelectionAccessory(
                conflicts: request.conflicts,
                languagePopup: languagePopup,
                alternativePopup: alternativePopup,
                alternativeModelsAreInstalled: alternatives.first?.isInstalled ?? false,
                language: request.language)
        }

        configureAutoResolveSuppression(on: alert, language: request.language)
        let primaryTitle = request.selectedModel.isInstalled
            ? request.language.text("Auswahl übernehmen", "Use selected model")
            : request.language.text("Herunterladen und übernehmen", "Download and use selected model")
        alert.addButton(withTitle: primaryTitle)
        if alternativePopup != nil {
            let alternativesInstalled = alternatives.first?.isInstalled ?? false
            alert.addButton(withTitle: request.language.text(
                alternativesInstalled ? "Kompatibles Modell übernehmen" : "Kompatibles Modell herunterladen",
                alternativesInstalled ? "Use compatible model" : "Download compatible model"))
        }
        alert.addButton(withTitle: request.language.text("Abbrechen", "Cancel"))
        NSApplication.shared.activate(ignoringOtherApps: true)
        let modalResponse = alert.runModal()

        return Self.resolveModelSelection(
            modalResponse: modalResponse,
            selectedModelID: request.selectedModel.model.id,
            selectedAlternativeID: selectedModelID(from: alternativePopup, options: alternatives),
            selectedLanguageCode: selectedLanguageCode(
                from: languagePopup,
                options: request.languages,
                fallback: request.suggestedLanguage),
            hasAlternativeButton: alternativePopup != nil,
            shouldAutoResolve: alert.suppressionButton?.state == .on)
    }

    func presentCapabilityChange(
        _ request: VoiceCapabilityChangePromptRequest
    ) -> VoiceCapabilityChangePromptResponse {
        let alert = NSAlert()
        alert.messageText = request.language.text("Modellwechsel erforderlich", "Change speech model")
        let first = request.options[0]
        alert.informativeText = request.language.text(
            first.isInstalled
                ? "Vorschlag: Wähle ein installiertes Modell, das diese Auswahl unterstützt."
                : "Kein installiertes Modell passt. Die aufgeführten Modelle müssen nach deiner Bestätigung heruntergeladen werden.",
            first.isInstalled
                ? "Suggested: choose an installed model that supports this option."
                : "No installed model matches. The listed models will download only after you confirm.")
        let popup = makeModelPopup(request.options, language: request.language)
        let label = request.language.text(
            first.isInstalled ? "Installiertes Modell" : "Modell zum Herunterladen",
            first.isInstalled ? "Installed model" : "Model to download")
        alert.accessoryView = makeAccessoryStack(label: label, control: popup)
        configureAutoResolveSuppression(on: alert, language: request.language)
        alert.addButton(withTitle: request.language.text(
            first.isInstalled ? "Modell übernehmen" : "Herunterladen und übernehmen",
            first.isInstalled ? "Use model" : "Download and use model"))
        alert.addButton(withTitle: request.language.text("Abbrechen", "Cancel"))
        NSApplication.shared.activate(ignoringOtherApps: true)
        let modalResponse = alert.runModal()

        return Self.resolveCapabilityChange(
            modalResponse: modalResponse,
            selectedModelID: selectedModelID(from: popup, options: request.options),
            shouldAutoResolve: alert.suppressionButton?.state == .on)
    }

    func presentModelManagement(language: AppLanguage) -> Bool {
        let alert = NSAlert()
        alert.messageText = language.text("Kein passendes Modell", "No compatible model")
        alert.informativeText = language.text(
            "Für diese Auswahl ist derzeit kein kompatibles Sprachmodell verfügbar.",
            "No compatible speech model is currently available for this option.")
        alert.addButton(withTitle: language.text("Modellverwaltung öffnen", "Open model management"))
        alert.addButton(withTitle: language.text("Abbrechen", "Cancel"))
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func resolveModelSelection(
        modalResponse: NSApplication.ModalResponse,
        selectedModelID: String,
        selectedAlternativeID: String?,
        selectedLanguageCode: String?,
        hasAlternativeButton: Bool,
        shouldAutoResolve: Bool
    ) -> VoiceModelSelectionPromptResponse {
        if hasAlternativeButton, modalResponse == .alertSecondButtonReturn,
           let selectedAlternativeID {
            return .useAlternative(modelID: selectedAlternativeID, shouldAutoResolve: shouldAutoResolve)
        }
        guard modalResponse == .alertFirstButtonReturn,
              let selectedLanguageCode else { return .cancel }
        return .useSelectedModel(
            modelID: selectedModelID,
            languageCode: selectedLanguageCode,
            shouldAutoResolve: shouldAutoResolve)
    }

    static func resolveCapabilityChange(
        modalResponse: NSApplication.ModalResponse,
        selectedModelID: String?,
        shouldAutoResolve: Bool
    ) -> VoiceCapabilityChangePromptResponse {
        guard modalResponse == .alertFirstButtonReturn,
              let selectedModelID else { return .cancel }
        return .apply(modelID: selectedModelID, shouldAutoResolve: shouldAutoResolve)
    }

    private func modelSelectionMessage(_ request: VoiceModelSelectionPromptRequest) -> String {
        let languageCode = request.language.embeddedInterfaceCode
        let languageName = request.suggestedLanguage.localizedDisplayName(
            interfaceLanguageCode: languageCode)
        let languageChange = request.originalLanguage == request.suggestedLanguage
            ? ""
            : request.language.text(
                "\nDie Eingabesprache wechselt von \(request.originalLanguage.localizedDisplayName(interfaceLanguageCode: languageCode)) zu \(languageName).",
                "\nThe input language changes from \(request.originalLanguage.localizedDisplayName(interfaceLanguageCode: languageCode)) to \(languageName).")
        return request.language.text(
            "\(request.selectedModel.model.displayName) unterstützt \(languageName).\(languageChange)",
            "\(request.selectedModel.model.displayName) supports \(languageName).\(languageChange)")
    }

    private func makeModelPopup(
        _ options: [VoiceModelPromptOption],
        language: AppLanguage
    ) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
        popup.setAccessibilityLabel(language.text("Kompatibles Sprachmodell", "Compatible speech model"))
        for option in options {
            let state = option.isInstalled
                ? language.text("installiert", "installed")
                : language.text("Download", "download")
            let paused = option.pausedCapabilities.isEmpty
                ? ""
                : language.text(
                    " · pausiert: \(option.pausedCapabilities.joined(separator: ", "))",
                    " · pauses: \(option.pausedCapabilities.joined(separator: ", "))")
            popup.addItem(withTitle: "\(option.model.displayName) · \(state)\(paused)")
            popup.lastItem?.representedObject = option.model.id
        }
        return popup
    }

    private func makeModelSelectionAccessory(
        conflicts: [String],
        languagePopup: NSPopUpButton?,
        alternativePopup: NSPopUpButton?,
        alternativeModelsAreInstalled: Bool,
        language: AppLanguage
    ) -> NSView {
        var views: [NSView] = []
        if !conflicts.isEmpty {
            let title = NSTextField(labelWithString: language.text(
                "Wird pausiert (Einstellung bleibt gespeichert)",
                "Paused (preference stays saved)"))
            title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            views.append(title)
            views.append(contentsOf: conflicts.map { NSTextField(wrappingLabelWithString: "• \($0)") })
        }
        if let languagePopup {
            views.append(makeAccessoryStack(
                label: language.text("Diktatsprache", "Dictation language"),
                control: languagePopup))
        }
        if let alternativePopup {
            views.append(makeAccessoryStack(
                label: language.text(
                    alternativeModelsAreInstalled
                        ? "Vorschlag: kompatibles installiertes Modell"
                        : "Vorschlag: kompatibles Modell zum Download",
                    alternativeModelsAreInstalled
                        ? "Suggestion: compatible installed model"
                        : "Suggestion: compatible model for download"),
                control: alternativePopup))
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let contentHeight = views.reduce(CGFloat(0)) { $0 + max($1.frame.height, 20) }
        let spacingHeight = CGFloat(max(views.count - 1, 0)) * stack.spacing
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: contentHeight + spacingHeight)
        return stack
    }

    private func makeLanguagePopup(
        languages: [DictationLanguage],
        selected: DictationLanguage,
        language: AppLanguage
    ) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
        popup.setAccessibilityLabel(language.text("Diktatsprache", "Dictation language"))
        for option in languages {
            popup.addItem(withTitle: option.localizedDisplayName(
                interfaceLanguageCode: language.embeddedInterfaceCode))
            popup.lastItem?.representedObject = option.rawValue
        }
        if let index = languages.firstIndex(of: selected) { popup.selectItem(at: index) }
        return popup
    }

    private func makeAccessoryStack(label: String, control: NSView) -> NSView {
        let title = NSTextField(labelWithString: label)
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let stack = NSStackView(views: [title, control])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 54)
        return stack
    }

    private func configureAutoResolveSuppression(on alert: NSAlert, language: AppLanguage) {
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = language.text(
            "Nicht mehr fragen (Auswahl automatisch anpassen)",
            "Don't ask again (automatically adjust selection)")
    }

    private func selectedModelID(
        from popup: NSPopUpButton?,
        options: [VoiceModelPromptOption]
    ) -> String? {
        guard let id = popup?.selectedItem?.representedObject as? String,
              options.contains(where: { $0.model.id == id }) else { return nil }
        return id
    }

    private func selectedLanguageCode(
        from popup: NSPopUpButton?,
        options: [DictationLanguage],
        fallback: DictationLanguage
    ) -> String? {
        guard let popup else { return fallback.rawValue }
        guard let rawValue = popup.selectedItem?.representedObject as? String,
              options.contains(where: { $0.rawValue == rawValue }) else { return nil }
        return rawValue
    }
}

struct VoiceModelPromptOption: Equatable {
    let model: VoiceModelDescriptor
    let isInstalled: Bool
    let pausedCapabilities: [String]
}

struct VoiceModelSelectionPromptRequest {
    let selectedModel: VoiceModelPromptOption
    let originalLanguage: DictationLanguage
    let suggestedLanguage: DictationLanguage
    let languages: [DictationLanguage]
    let conflicts: [String]
    let alternatives: [VoiceModelPromptOption]
    let language: AppLanguage
}

enum VoiceModelSelectionPromptResponse: Equatable {
    case useSelectedModel(modelID: String, languageCode: String, shouldAutoResolve: Bool)
    case useAlternative(modelID: String, shouldAutoResolve: Bool)
    case cancel
}

struct VoiceCapabilityChangePromptRequest {
    let options: [VoiceModelPromptOption]
    let language: AppLanguage
}

enum VoiceCapabilityChangePromptResponse: Equatable {
    case apply(modelID: String, shouldAutoResolve: Bool)
    case cancel
}
