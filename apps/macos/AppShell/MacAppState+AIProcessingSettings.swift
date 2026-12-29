import AIProcessingCore

extension MacAppState {
    var aiProcessingEnabled: Bool {
        get { aiProcessingSettingsController.settings.enabled }
        set { aiProcessingSettingsController.setEnabled(newValue) }
    }

    var selectedAIModelID: String? {
        get { aiProcessingSettingsController.settings.selectedModelID }
        set {
            aiProcessingSettingsController.setSelectedModelID(newValue)
            aiProviderController.selectedAIModelDidChange()
        }
    }

    var aiProcessingApplyDuringLiveInsertion: Bool {
        get { aiProcessingSettingsController.settings.applyDuringLiveInsertion }
        set { aiProcessingSettingsController.setApplyDuringLiveInsertion(newValue) }
    }

    var aiProcessingApplyToFinalResult: Bool {
        get { aiProcessingSettingsController.settings.applyToFinalResult }
        set { aiProcessingSettingsController.setApplyToFinalResult(newValue) }
    }

    var aiTaskCleanupEnabled: Bool {
        get { aiProcessingSettingsController.settings.selection.cleanupEnabled }
        set { aiProcessingSettingsController.setCleanupEnabled(newValue) }
    }

    var aiTaskToneEnabled: Bool {
        get { aiProcessingSettingsController.settings.selection.toneEnabled }
        set { aiProcessingSettingsController.setToneEnabled(newValue) }
    }

    var aiTaskSalutationEnabled: Bool {
        get { aiProcessingSettingsController.settings.selection.salutationEnabled }
        set { aiProcessingSettingsController.setSalutationEnabled(newValue) }
    }

    var aiTaskFormatEnabled: Bool {
        get { aiProcessingSettingsController.settings.selection.formatEnabled }
        set { aiProcessingSettingsController.setFormatEnabled(newValue) }
    }

    var aiRevisionGoal: AIRevisionGoal {
        get { aiProcessingSettingsController.settings.selection.revisionGoal }
        set { aiProcessingSettingsController.setRevisionGoal(newValue) }
    }

    var aiFormattingMode: AIFormattingMode {
        get { aiProcessingSettingsController.settings.selection.formattingMode }
        set { aiProcessingSettingsController.setFormattingMode(newValue) }
    }

    var aiWritingStyle: AIWritingStyle {
        get { aiProcessingSettingsController.settings.selection.writingStyle }
        set { aiProcessingSettingsController.setWritingStyle(newValue) }
    }

    var aiSalutation: AISalutation {
        get { aiProcessingSettingsController.settings.selection.salutation }
        set { aiProcessingSettingsController.setSalutation(newValue) }
    }

    /// 0...1 — stärkere Bereinigung nach rechts; nur sinnvoll bei aktiver Bereinigungs-Aufgabe.
    var aiCleanupIntensity: Double {
        get { aiProcessingSettingsController.settings.selection.cleanupIntensity }
        set { aiProcessingSettingsController.setCleanupIntensity(newValue) }
    }
}
