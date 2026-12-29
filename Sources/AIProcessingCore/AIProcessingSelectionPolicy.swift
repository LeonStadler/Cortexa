public struct AIProcessingSelection: Equatable, Sendable {
    public var cleanupEnabled: Bool
    public var toneEnabled: Bool
    public var salutationEnabled: Bool
    public var formatEnabled: Bool
    public var cleanupIntensity: Double
    public var formattingMode: AIFormattingMode
    public var writingStyle: AIWritingStyle
    public var salutation: AISalutation
    public var revisionGoal: AIRevisionGoal

    public init(
        cleanupEnabled: Bool,
        toneEnabled: Bool,
        salutationEnabled: Bool,
        formatEnabled: Bool,
        cleanupIntensity: Double,
        formattingMode: AIFormattingMode,
        writingStyle: AIWritingStyle,
        salutation: AISalutation,
        revisionGoal: AIRevisionGoal
    ) {
        self.cleanupEnabled = cleanupEnabled
        self.toneEnabled = toneEnabled
        self.salutationEnabled = salutationEnabled
        self.formatEnabled = formatEnabled
        self.cleanupIntensity = cleanupIntensity
        self.formattingMode = formattingMode
        self.writingStyle = writingStyle
        self.salutation = salutation
        self.revisionGoal = revisionGoal
    }
}

public enum AIProcessingSelectionPolicy {
    public static func normalize(_ selection: AIProcessingSelection) -> AIProcessingSelection {
        var normalized = selection

        if !normalized.cleanupEnabled && !normalized.toneEnabled
            && !normalized.salutationEnabled && !normalized.formatEnabled
        {
            normalized.cleanupEnabled = true
            if normalized.cleanupIntensity < 0.05 {
                normalized.cleanupIntensity = 0.5
            }
        }

        if !normalized.formattingMode.allowedWritingStyles.contains(normalized.writingStyle) {
            normalized.writingStyle = .none
        }

        if !normalized.formattingMode.supportsSalutation && normalized.salutation != .none {
            normalized.salutation = .none
        }

        if normalized.formatEnabled {
            normalized.revisionGoal = .adaptFormat
        } else if normalized.toneEnabled {
            normalized.revisionGoal = .adjustTone
        } else if normalized.salutationEnabled {
            normalized.revisionGoal = .adjustSalutation
        } else {
            normalized.revisionGoal = .cleanup
        }

        return normalized
    }
}
