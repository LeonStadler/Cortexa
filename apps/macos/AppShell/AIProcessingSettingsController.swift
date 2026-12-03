import AIProcessingCore
import Combine
import Foundation

struct AIProcessingSettingsSnapshot: Equatable {
    var enabled: Bool
    var selectedModelID: String?
    var applyDuringLiveInsertion: Bool
    var applyToFinalResult: Bool
    var selection: AIProcessingSelection
}

@MainActor
final class AIProcessingSettingsController: ObservableObject {
    @Published private(set) var settings: AIProcessingSettingsSnapshot
    @Published private(set) var liveRewriteScope: LiveRewriteScope
    @Published private(set) var contextAwarenessMode: ContextAwarenessMode

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: AIProcessingSettingsSnapshot,
        initialLiveRewriteScope: LiveRewriteScope,
        initialContextAwarenessMode: ContextAwarenessMode,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.liveRewriteScope = initialLiveRewriteScope
        self.contextAwarenessMode = initialContextAwarenessMode
        self.preferencesStore = preferencesStore
    }

    var availableWritingStyles: [AIWritingStyle] {
        settings.selection.formattingMode.allowedWritingStyles
    }

    var formattingModeSupportsSalutation: Bool {
        settings.selection.formattingMode.supportsSalutation
    }

    var showsModeControls: Bool {
        settings.selection.formatEnabled
    }

    var showsWritingStyleControls: Bool {
        settings.selection.toneEnabled
    }

    var showsSalutationControls: Bool {
        settings.selection.salutationEnabled && formattingModeSupportsSalutation
    }

    var derivedRevisionGoal: AIRevisionGoal {
        if settings.selection.formatEnabled { return .adaptFormat }
        if settings.selection.toneEnabled { return .adjustTone }
        if settings.selection.salutationEnabled { return .adjustSalutation }
        return .cleanup
    }

    func setEnabled(_ enabled: Bool) {
        var updated = settings
        updated.enabled = enabled
        commit(updated)
    }

    func setLiveRewriteScope(_ liveRewriteScope: LiveRewriteScope) {
        guard self.liveRewriteScope != liveRewriteScope else { return }
        self.liveRewriteScope = liveRewriteScope
        preferencesStore.save(liveRewriteScope.rawValue, forKey: MacAppPreferencesStore.Keys.liveRewriteScope)
    }

    func setContextAwarenessMode(_ contextAwarenessMode: ContextAwarenessMode) {
        guard self.contextAwarenessMode != contextAwarenessMode else { return }
        self.contextAwarenessMode = contextAwarenessMode
        preferencesStore.save(
            contextAwarenessMode.rawValue,
            forKey: MacAppPreferencesStore.Keys.contextAwarenessMode)
    }

    func setSelectedModelID(_ modelID: String?) {
        var updated = settings
        updated.selectedModelID = modelID
        commit(updated)
    }

    func setApplyDuringLiveInsertion(_ isEnabled: Bool) {
        var updated = settings
        updated.applyDuringLiveInsertion = isEnabled
        commit(updated)
    }

    func setApplyToFinalResult(_ isEnabled: Bool) {
        var updated = settings
        updated.applyToFinalResult = isEnabled
        commit(updated)
    }

    func setCleanupEnabled(_ isEnabled: Bool) {
        updateTaskSelection { $0.cleanupEnabled = isEnabled }
    }

    func setToneEnabled(_ isEnabled: Bool) {
        updateTaskSelection { $0.toneEnabled = isEnabled }
    }

    func setSalutationEnabled(_ isEnabled: Bool) {
        updateTaskSelection { $0.salutationEnabled = isEnabled }
    }

    func setFormatEnabled(_ isEnabled: Bool) {
        updateTaskSelection { $0.formatEnabled = isEnabled }
    }

    func setRevisionGoal(_ revisionGoal: AIRevisionGoal) {
        updateSelection { $0.revisionGoal = revisionGoal }
    }

    func setFormattingMode(_ formattingMode: AIFormattingMode) {
        updateTaskSelection { $0.formattingMode = formattingMode }
    }

    func setWritingStyle(_ writingStyle: AIWritingStyle) {
        let allowedStyles = settings.selection.formattingMode.allowedWritingStyles
        let resolvedStyle = allowedStyles.contains(writingStyle) ? writingStyle : .none
        updateSelection { $0.writingStyle = resolvedStyle }
    }

    func setSalutation(_ salutation: AISalutation) {
        let resolvedSalutation = settings.selection.formattingMode.supportsSalutation
            ? salutation : .none
        updateSelection { $0.salutation = resolvedSalutation }
    }

    func setCleanupIntensity(_ intensity: Double) {
        let clampedIntensity = min(1, max(0, intensity))
        updateSelection { $0.cleanupIntensity = clampedIntensity }
    }

    func sanitizeSelections() {
        var updated = settings
        updated.selection = normalizedSelection(updated.selection)
        commit(updated)
    }

    func processingConfiguration(isSelectedModelAvailable: Bool) -> AIProcessingConfiguration {
        let selection = settings.selection
        let style = selection.toneEnabled && availableWritingStyles.contains(selection.writingStyle)
            ? selection.writingStyle : .none
        let salutation = selection.salutationEnabled && formattingModeSupportsSalutation
            ? selection.salutation : .none

        return AIProcessingConfiguration(
            enabled: settings.enabled && isSelectedModelAvailable,
            selectedModelID: settings.selectedModelID,
            applyDuringLiveInsertion: settings.applyDuringLiveInsertion,
            applyToFinalResult: settings.applyToFinalResult,
            revisionGoal: derivedRevisionGoal,
            formattingMode: selection.formattingMode,
            style: style,
            salutation: salutation,
            cleanupEnabled: selection.cleanupEnabled,
            cleanupIntensity: selection.cleanupIntensity,
            toneAdjustmentEnabled: selection.toneEnabled,
            salutationAdjustmentEnabled: selection.salutationEnabled,
            formatAdaptationEnabled: selection.formatEnabled
        )
    }

    private func updateTaskSelection(
        _ update: (inout AIProcessingSelection) -> Void
    ) {
        var updated = settings
        update(&updated.selection)
        updated.selection = normalizedSelection(updated.selection)
        commit(updated)
    }

    private func updateSelection(
        _ update: (inout AIProcessingSelection) -> Void
    ) {
        var updated = settings
        update(&updated.selection)
        commit(updated)
    }

    private func normalizedSelection(_ selection: AIProcessingSelection) -> AIProcessingSelection {
        var clamped = selection
        clamped.cleanupIntensity = min(1, max(0, clamped.cleanupIntensity))
        return AIProcessingSelectionPolicy.normalize(clamped)
    }

    private func commit(_ updated: AIProcessingSettingsSnapshot) {
        let previous = settings
        guard updated != previous else { return }
        settings = updated
        persistChanges(from: previous, to: updated)
    }

    private func persistChanges(
        from previous: AIProcessingSettingsSnapshot,
        to updated: AIProcessingSettingsSnapshot
    ) {
        persist(previous.enabled, updated.enabled, key: MacAppPreferencesStore.Keys.aiProcessingEnabled)
        if previous.selectedModelID != updated.selectedModelID {
            preferencesStore.save(updated.selectedModelID, forKey: MacAppPreferencesStore.Keys.selectedAIModelID)
        }
        persist(
            previous.applyDuringLiveInsertion,
            updated.applyDuringLiveInsertion,
            key: MacAppPreferencesStore.Keys.aiProcessingApplyDuringLiveInsertion
        )
        persist(
            previous.applyToFinalResult,
            updated.applyToFinalResult,
            key: MacAppPreferencesStore.Keys.aiProcessingApplyToFinalResult
        )
        persist(
            previous.selection.cleanupEnabled,
            updated.selection.cleanupEnabled,
            key: MacAppPreferencesStore.Keys.aiTaskCleanupEnabled
        )
        persist(
            previous.selection.toneEnabled,
            updated.selection.toneEnabled,
            key: MacAppPreferencesStore.Keys.aiTaskToneEnabled
        )
        persist(
            previous.selection.salutationEnabled,
            updated.selection.salutationEnabled,
            key: MacAppPreferencesStore.Keys.aiTaskSalutationEnabled
        )
        persist(
            previous.selection.formatEnabled,
            updated.selection.formatEnabled,
            key: MacAppPreferencesStore.Keys.aiTaskFormatEnabled
        )
        persist(
            previous.selection.revisionGoal.rawValue,
            updated.selection.revisionGoal.rawValue,
            key: MacAppPreferencesStore.Keys.aiRevisionGoal
        )
        persist(
            previous.selection.formattingMode.rawValue,
            updated.selection.formattingMode.rawValue,
            key: MacAppPreferencesStore.Keys.aiFormattingMode
        )
        persist(
            previous.selection.writingStyle.rawValue,
            updated.selection.writingStyle.rawValue,
            key: MacAppPreferencesStore.Keys.aiWritingStyle
        )
        persist(
            previous.selection.salutation.rawValue,
            updated.selection.salutation.rawValue,
            key: MacAppPreferencesStore.Keys.aiSalutation
        )
        persist(
            previous.selection.cleanupIntensity,
            updated.selection.cleanupIntensity,
            key: MacAppPreferencesStore.Keys.aiCleanupIntensity
        )
    }

    private func persist<Value: Equatable>(_ previous: Value, _ updated: Value, key: String) {
        guard previous != updated else { return }
        preferencesStore.save(updated, forKey: key)
    }
}
