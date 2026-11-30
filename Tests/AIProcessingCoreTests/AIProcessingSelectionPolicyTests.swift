import XCTest
@testable import AIProcessingCore

final class AIProcessingSelectionPolicyTests: XCTestCase {
    func testEnablesCleanupAndRestoresUsefulIntensityWhenNoTaskIsSelected() {
        let normalized = AIProcessingSelectionPolicy.normalize(
            makeSelection(
                cleanupEnabled: false,
                toneEnabled: false,
                salutationEnabled: false,
                formatEnabled: false,
                cleanupIntensity: 0,
                formattingMode: .plainText,
                writingStyle: .none,
                salutation: .none,
                revisionGoal: .adaptFormat
            )
        )

        XCTAssertTrue(normalized.cleanupEnabled)
        XCTAssertEqual(normalized.cleanupIntensity, 0.5)
        XCTAssertEqual(normalized.revisionGoal, .cleanup)
    }

    func testRemovesWritingStyleAndSalutationUnsupportedByFormattingMode() {
        let normalized = AIProcessingSelectionPolicy.normalize(
            makeSelection(
                cleanupEnabled: true,
                toneEnabled: true,
                salutationEnabled: true,
                formatEnabled: true,
                cleanupIntensity: 0.4,
                formattingMode: .documentation,
                writingStyle: .friendlyConfident,
                salutation: .formal,
                revisionGoal: .cleanup
            )
        )

        XCTAssertEqual(normalized.writingStyle, .none)
        XCTAssertEqual(normalized.salutation, .none)
        XCTAssertEqual(normalized.revisionGoal, .adaptFormat)
    }

    func testRevisionGoalUsesFormatThenToneThenSalutationPriority() {
        XCTAssertEqual(
            AIProcessingSelectionPolicy.normalize(
                makeSelection(
                    cleanupEnabled: true,
                    toneEnabled: true,
                    salutationEnabled: true,
                    formatEnabled: true,
                    cleanupIntensity: 0.4,
                    formattingMode: .email,
                    writingStyle: .business,
                    salutation: .formal,
                    revisionGoal: .cleanup
                )
            ).revisionGoal,
            .adaptFormat)
        XCTAssertEqual(
            AIProcessingSelectionPolicy.normalize(
                makeSelection(
                    cleanupEnabled: true,
                    toneEnabled: true,
                    salutationEnabled: true,
                    formatEnabled: false,
                    cleanupIntensity: 0.4,
                    formattingMode: .email,
                    writingStyle: .business,
                    salutation: .formal,
                    revisionGoal: .cleanup
                )
            ).revisionGoal,
            .adjustTone)
        XCTAssertEqual(
            AIProcessingSelectionPolicy.normalize(
                makeSelection(
                    cleanupEnabled: true,
                    toneEnabled: false,
                    salutationEnabled: true,
                    formatEnabled: false,
                    cleanupIntensity: 0.4,
                    formattingMode: .email,
                    writingStyle: .business,
                    salutation: .formal,
                    revisionGoal: .cleanup
                )
            ).revisionGoal,
            .adjustSalutation)
    }

    func testValidSelectionAndIntensityAtMinimumBoundaryRemainUnchanged() {
        let selection = makeSelection(
            cleanupEnabled: true,
            toneEnabled: false,
            salutationEnabled: true,
            formatEnabled: false,
            cleanupIntensity: 0.05,
            formattingMode: .email,
            writingStyle: .business,
            salutation: .formal,
            revisionGoal: .adjustSalutation)

        XCTAssertEqual(AIProcessingSelectionPolicy.normalize(selection), selection)
    }

    private func makeSelection(
        cleanupEnabled: Bool,
        toneEnabled: Bool,
        salutationEnabled: Bool,
        formatEnabled: Bool,
        cleanupIntensity: Double,
        formattingMode: AIFormattingMode,
        writingStyle: AIWritingStyle,
        salutation: AISalutation,
        revisionGoal: AIRevisionGoal
    ) -> AIProcessingSelection {
        AIProcessingSelection(
            cleanupEnabled: cleanupEnabled,
            toneEnabled: toneEnabled,
            salutationEnabled: salutationEnabled,
            formatEnabled: formatEnabled,
            cleanupIntensity: cleanupIntensity,
            formattingMode: formattingMode,
            writingStyle: writingStyle,
            salutation: salutation,
            revisionGoal: revisionGoal)
    }
}
