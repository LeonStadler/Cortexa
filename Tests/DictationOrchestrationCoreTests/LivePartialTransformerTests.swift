import ASRCore
import Foundation
import SessionCore
import XCTest
@testable import DictationOrchestrationCore

final class LivePartialTransformerTests: XCTestCase {
    func testPrepareNormalizesAndFiltersLiveSpeechArtifacts() throws {
        let transformer = LivePartialTransformer()

        XCTAssertNil(transformer.prepare(PartialTranscript(text: "(music)", sequenceNumber: 1)))
        let prepared = try XCTUnwrap(transformer.prepare(
            PartialTranscript(text: "  kurze\n  Sprache  ", sequenceNumber: 2)))

        XCTAssertEqual(prepared.text, "kurze Sprache")
        XCTAssertEqual(prepared.sequenceNumber, 2)
    }

    func testRequestTransformsStablePrefixWithSnippetsAndPreservesOpenTail() throws {
        let transformer = LivePartialTransformer(
            stabilizer: StreamingCommitStabilizer(
                stabilityThreshold: 1,
                rewriteScope: .currentSentence))
        let partial = PartialTranscript(text: "Hallo. offener tail", sequenceNumber: 8)
        let stable = transformer.stabilize(partial)
        var snippetInput: String?

        let request = transformer.makeRequest(
            from: partial,
            stableCommit: stable,
            generation: 3,
            locale: Locale(identifier: "de_DE"),
            applySnippets: { text, _ in
                snippetInput = text
                return text.replacingOccurrences(of: "Hallo", with: "Guten Tag")
            })

        XCTAssertEqual(stable.committedPrefix, "Hallo. ")
        XCTAssertEqual(stable.tail, "offener tail")
        XCTAssertEqual(snippetInput, "Hallo. ")
        XCTAssertEqual(request, LiveInsertionRequest(
            generation: 3,
            sequence: 8,
            text: "Guten Tag. offener tail"))
    }

    func testRequestClampsNegativeSequenceToZero() {
        let transformer = LivePartialTransformer()
        let partial = PartialTranscript(text: "tail", sequenceNumber: -4)

        let request = transformer.makeRequest(
            from: partial,
            stableCommit: StableCommitResult(committedPrefix: "", tail: "tail"),
            generation: 9,
            locale: Locale(identifier: "en_US"),
            applySnippets: { text, _ in text })

        XCTAssertEqual(request.sequence, 0)
    }
}
