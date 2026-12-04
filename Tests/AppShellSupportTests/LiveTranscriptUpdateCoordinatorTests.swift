import ASRCore
import DictationOrchestrationCore
import Foundation
import SessionCore
import XCTest
@testable import AppShellSupport

final class LiveTranscriptUpdateCoordinatorTests: XCTestCase {
    func testAdmissionGateWaitsForSpeechOnlyWhenNoTargetIsBound() {
        XCTAssertFalse(LiveTranscriptAdmissionPolicy.shouldAcceptPartial(
            hasLockedTarget: false,
            speechActivityDetected: false))
        XCTAssertTrue(LiveTranscriptAdmissionPolicy.shouldAcceptPartial(
            hasLockedTarget: false,
            speechActivityDetected: true))
        XCTAssertTrue(LiveTranscriptAdmissionPolicy.shouldAcceptPartial(
            hasLockedTarget: true,
            speechActivityDetected: false))
    }

    func testPrepareFiltersEmptySpeechArtifactsBeforeQueueing() {
        let coordinator = LiveTranscriptUpdateCoordinator()

        XCTAssertNil(coordinator.prepare(PartialTranscript(text: "(music)", sequenceNumber: 1)))
        XCTAssertEqual(
            coordinator.prepare(PartialTranscript(text: "  kurze Sprache  ", sequenceNumber: 2))?.text,
            "kurze Sprache")
    }

    func testRequestAppliesSnippetsToStablePrefixAndKeepsTail() throws {
        let coordinator = LiveTranscriptUpdateCoordinator()
        coordinator.configure(
            generation: 3,
            stabilizer: StreamingCommitStabilizer(
                stabilityThreshold: 1,
                rewriteScope: .currentSentence))
        var committed: StableCommitResult?
        var snippetInput: String?

        let request = coordinator.makeRequest(
            from: PartialTranscript(text: "Hallo. offener tail", sequenceNumber: 8),
            generation: 3,
            locale: Locale(identifier: "de_DE"),
            applySnippets: { text, _ in
                snippetInput = text
                return text.replacingOccurrences(of: "Hallo", with: "Guten Tag")
            },
            applyStableCommit: { result in
                committed = result
                return true
            })

        let unwrappedRequest = try XCTUnwrap(request)
        XCTAssertEqual(committed?.committedPrefix, "Hallo. ")
        XCTAssertEqual(committed?.tail, "offener tail")
        XCTAssertEqual(snippetInput, "Hallo. ")
        XCTAssertEqual(unwrappedRequest, LiveInsertionRequest(
            generation: 3,
            sequence: 8,
            text: "Guten Tag. offener tail"))
        XCTAssertEqual(coordinator.currentVersion, LiveInsertionVersion(generation: 3, sequence: 8))
    }

    func testOlderPartialRequestDoesNotRegressTheAcceptedVersion() throws {
        let coordinator = LiveTranscriptUpdateCoordinator()
        coordinator.configure(generation: 4, stabilizer: StreamingCommitStabilizer())

        _ = coordinator.makeRequest(
            from: PartialTranscript(text: "neu", sequenceNumber: 10),
            generation: 4,
            locale: Locale(identifier: "de_DE"),
            applySnippets: { text, _ in text },
            applyStableCommit: { _ in true })
        let olderRequest = try XCTUnwrap(coordinator.makeRequest(
            from: PartialTranscript(text: "alt", sequenceNumber: 9),
            generation: 4,
            locale: Locale(identifier: "de_DE"),
            applySnippets: { text, _ in text },
            applyStableCommit: { _ in true }))

        XCTAssertEqual(olderRequest.sequence, 9)
        XCTAssertEqual(coordinator.currentVersion, LiveInsertionVersion(generation: 4, sequence: 10))
    }

    func testInvalidatedGenerationRejectsQueuedPartialBeforeSessionMutation() {
        let coordinator = LiveTranscriptUpdateCoordinator()
        coordinator.configure(generation: 11, stabilizer: StreamingCommitStabilizer())
        coordinator.invalidate(to: 12)
        var stableCommitWasApplied = false

        let request = coordinator.makeRequest(
            from: PartialTranscript(text: "stale text", sequenceNumber: 1),
            generation: 11,
            locale: Locale(identifier: "de_DE"),
            applySnippets: { text, _ in text },
            applyStableCommit: { _ in
                stableCommitWasApplied = true
                return true
            })

        XCTAssertNil(request)
        XCTAssertFalse(stableCommitWasApplied)
        XCTAssertNil(coordinator.currentVersion)
    }
}
