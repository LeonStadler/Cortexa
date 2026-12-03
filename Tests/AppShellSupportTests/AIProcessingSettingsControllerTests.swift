#if canImport(XCTest)
import AIProcessingCore
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class AIProcessingSettingsControllerTests: XCTestCase {
    func testSettersPersistAllAIProcessingPreferences() {
        let defaultsName = "AIProcessingSettingsControllerTests.persist.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let controller = makeController(
            initialSettings: makeSettings(),
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)

        controller.setEnabled(true)
        controller.setSelectedModelID("local-model")
        controller.setApplyDuringLiveInsertion(true)
        controller.setApplyToFinalResult(false)
        controller.setToneEnabled(true)
        controller.setSalutationEnabled(true)
        controller.setFormatEnabled(true)
        controller.setRevisionGoal(.cleanup)
        controller.setFormattingMode(.email)
        controller.setWritingStyle(.business)
        controller.setSalutation(.formal)
        controller.setCleanupIntensity(1.4)

        XCTAssertTrue(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.aiProcessingEnabled))
        XCTAssertEqual(userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedAIModelID), "local-model")
        XCTAssertTrue(userDefaults.bool(
            forKey: MacAppPreferencesStore.Keys.aiProcessingApplyDuringLiveInsertion))
        XCTAssertFalse(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.aiProcessingApplyToFinalResult))
        XCTAssertTrue(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.aiTaskToneEnabled))
        XCTAssertTrue(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.aiTaskSalutationEnabled))
        XCTAssertTrue(userDefaults.bool(forKey: MacAppPreferencesStore.Keys.aiTaskFormatEnabled))
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiRevisionGoal),
            AIRevisionGoal.adaptFormat.rawValue
        )
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiFormattingMode),
            AIFormattingMode.email.rawValue
        )
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiWritingStyle),
            AIWritingStyle.business.rawValue
        )
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiSalutation),
            AISalutation.formal.rawValue
        )
        XCTAssertEqual(
            userDefaults.double(forKey: MacAppPreferencesStore.Keys.aiCleanupIntensity),
            1
        )
        XCTAssertEqual(controller.settings.selection.revisionGoal, .adaptFormat)
    }

    func testLiveRewriteScopeSetterPersistsPreferenceAndIgnoresNoOp() {
        let defaultsName = "AIProcessingSettingsControllerTests.live-scope.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let controller = makeController(
            initialSettings: makeSettings(),
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)

        controller.setLiveRewriteScope(.currentParagraph)
        controller.setLiveRewriteScope(.currentParagraph)

        XCTAssertEqual(controller.liveRewriteScope, .currentParagraph)
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.liveRewriteScope),
            LiveRewriteScope.currentParagraph.rawValue)
    }

    func testContextAwarenessModeSetterPersistsPreferenceAndIgnoresNoOp() {
        let defaultsName = "AIProcessingSettingsControllerTests.context-awareness.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let controller = makeController(
            initialSettings: makeSettings(),
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)

        controller.setContextAwarenessMode(.liveAndFinal)
        controller.setContextAwarenessMode(.liveAndFinal)

        XCTAssertEqual(controller.contextAwarenessMode, .liveAndFinal)
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.contextAwarenessMode),
            ContextAwarenessMode.liveAndFinal.rawValue)
    }

    func testTaskSelectionNormalizationRestoresCleanupAndDerivedRevisionGoal() {
        let defaultsName = "AIProcessingSettingsControllerTests.normalize.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let initialSettings = AIProcessingSettingsSnapshot(
            enabled: false,
            selectedModelID: nil,
            applyDuringLiveInsertion: false,
            applyToFinalResult: true,
            selection: AIProcessingSelection(
                cleanupEnabled: false,
                toneEnabled: false,
                salutationEnabled: false,
                formatEnabled: false,
                cleanupIntensity: 0.01,
                formattingMode: .asSpoken,
                writingStyle: .none,
                salutation: .none,
                revisionGoal: .adaptFormat
            )
        )
        let controller = makeController(
            initialSettings: initialSettings,
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)

        controller.setCleanupEnabled(false)

        XCTAssertTrue(controller.settings.selection.cleanupEnabled)
        XCTAssertEqual(controller.settings.selection.cleanupIntensity, 0.5)
        XCTAssertEqual(controller.settings.selection.revisionGoal, .cleanup)
        XCTAssertEqual(userDefaults.object(forKey: MacAppPreferencesStore.Keys.aiTaskCleanupEnabled) as? Bool, true)
        XCTAssertEqual(
            userDefaults.double(forKey: MacAppPreferencesStore.Keys.aiCleanupIntensity),
            0.5
        )
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiRevisionGoal),
            AIRevisionGoal.cleanup.rawValue
        )

        controller.setToneEnabled(true)
        XCTAssertEqual(controller.settings.selection.revisionGoal, .adjustTone)
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiRevisionGoal),
            AIRevisionGoal.adjustTone.rawValue
        )
    }

    func testFormattingModeSanitizesUnsupportedStyleAndSalutation() {
        let defaultsName = "AIProcessingSettingsControllerTests.formatting.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let initialSettings = AIProcessingSettingsSnapshot(
            enabled: false,
            selectedModelID: nil,
            applyDuringLiveInsertion: false,
            applyToFinalResult: true,
            selection: AIProcessingSelection(
                cleanupEnabled: true,
                toneEnabled: true,
                salutationEnabled: true,
                formatEnabled: true,
                cleanupIntensity: 0.5,
                formattingMode: .email,
                writingStyle: .business,
                salutation: .formal,
                revisionGoal: .cleanup
            )
        )
        let controller = makeController(
            initialSettings: initialSettings,
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)

        controller.setFormattingMode(.documentation)

        XCTAssertEqual(controller.settings.selection.writingStyle, .none)
        XCTAssertEqual(controller.settings.selection.salutation, .none)
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiWritingStyle),
            AIWritingStyle.none.rawValue
        )
        XCTAssertEqual(
            userDefaults.string(forKey: MacAppPreferencesStore.Keys.aiSalutation),
            AISalutation.none.rawValue
        )
        XCTAssertFalse(controller.formattingModeSupportsSalutation)
        XCTAssertEqual(controller.availableWritingStyles, AIFormattingMode.documentation.allowedWritingStyles)

        controller.setWritingStyle(.business)
        controller.setSalutation(.formal)
        XCTAssertEqual(controller.settings.selection.writingStyle, .none)
        XCTAssertEqual(controller.settings.selection.salutation, .none)
    }

    func testClearingModelSelectionRemovesPersistedIdentifier() {
        let defaultsName = "AIProcessingSettingsControllerTests.model.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let controller = makeController(
            initialSettings: makeSettings(),
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)

        controller.setSelectedModelID("model-id")
        XCTAssertEqual(userDefaults.string(forKey: MacAppPreferencesStore.Keys.selectedAIModelID), "model-id")

        controller.setSelectedModelID(nil)
        XCTAssertNil(userDefaults.object(forKey: MacAppPreferencesStore.Keys.selectedAIModelID))
        XCTAssertNil(controller.settings.selectedModelID)
    }

    func testProcessingConfigurationIsAnImmutableEffectiveSnapshot() {
        let defaultsName = "AIProcessingSettingsControllerTests.configuration.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        defer { userDefaults.removePersistentDomain(forName: defaultsName) }
        let initialSettings = AIProcessingSettingsSnapshot(
            enabled: true,
            selectedModelID: "selected-model",
            applyDuringLiveInsertion: true,
            applyToFinalResult: false,
            selection: AIProcessingSelection(
                cleanupEnabled: true,
                toneEnabled: true,
                salutationEnabled: true,
                formatEnabled: true,
                cleanupIntensity: 0.7,
                formattingMode: .email,
                writingStyle: .business,
                salutation: .formal,
                revisionGoal: .cleanup
            )
        )
        let controller = makeController(
            initialSettings: initialSettings,
            initialLiveRewriteScope: .currentSentence,
            initialContextAwarenessMode: .finalOnly,
            userDefaults: userDefaults)
        controller.sanitizeSelections()

        let availableConfiguration = controller.processingConfiguration(isSelectedModelAvailable: true)
        let unavailableConfiguration = controller.processingConfiguration(isSelectedModelAvailable: false)
        controller.setToneEnabled(false)
        controller.setFormatEnabled(false)

        XCTAssertTrue(availableConfiguration.enabled)
        XCTAssertFalse(unavailableConfiguration.enabled)
        XCTAssertEqual(availableConfiguration.selectedModelID, "selected-model")
        XCTAssertTrue(availableConfiguration.applyDuringLiveInsertion)
        XCTAssertFalse(availableConfiguration.applyToFinalResult)
        XCTAssertEqual(availableConfiguration.revisionGoal, .adaptFormat)
        XCTAssertEqual(availableConfiguration.style, .business)
        XCTAssertEqual(availableConfiguration.salutation, .formal)
        XCTAssertTrue(availableConfiguration.cleanupEnabled)
        XCTAssertEqual(availableConfiguration.cleanupIntensity, 0.7)
        XCTAssertTrue(availableConfiguration.toneAdjustmentEnabled)
        XCTAssertTrue(availableConfiguration.salutationAdjustmentEnabled)
        XCTAssertTrue(availableConfiguration.formatAdaptationEnabled)
        XCTAssertFalse(controller.processingConfiguration(isSelectedModelAvailable: true).formatAdaptationEnabled)
        XCTAssertEqual(controller.derivedRevisionGoal, .adjustSalutation)
        XCTAssertTrue(controller.showsSalutationControls)
    }

    private func makeController(
        initialSettings: AIProcessingSettingsSnapshot,
        initialLiveRewriteScope: LiveRewriteScope,
        initialContextAwarenessMode: ContextAwarenessMode,
        userDefaults: UserDefaults
    ) -> AIProcessingSettingsController {
        AIProcessingSettingsController(
            initialSettings: initialSettings,
            initialLiveRewriteScope: initialLiveRewriteScope,
            initialContextAwarenessMode: initialContextAwarenessMode,
            preferencesStore: MacAppPreferencesStore(userDefaults: userDefaults)
        )
    }

    private func makeSettings() -> AIProcessingSettingsSnapshot {
        AIProcessingSettingsSnapshot(
            enabled: false,
            selectedModelID: nil,
            applyDuringLiveInsertion: false,
            applyToFinalResult: true,
            selection: AIProcessingSelection(
                cleanupEnabled: true,
                toneEnabled: false,
                salutationEnabled: false,
                formatEnabled: false,
                cleanupIntensity: 0.5,
                formattingMode: .asSpoken,
                writingStyle: .none,
                salutation: .none,
                revisionGoal: .cleanup
            )
        )
    }
}
#endif
