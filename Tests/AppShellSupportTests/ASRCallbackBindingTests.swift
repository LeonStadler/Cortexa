import ASRCore
import XCTest
@testable import AppShellSupport

final class ASRCallbackBindingTests: XCTestCase {
    func testBindingRejectsCallbacksAfterSessionChanges() {
        let binding = ASRCallbackBinding()
        let engine = WhisperCppEngine()
        let firstSessionID = UUID()
        let secondSessionID = UUID()

        let firstGeneration = binding.bind(engine: engine, sessionID: firstSessionID)
        XCTAssertTrue(binding.accepts(
            generation: firstGeneration,
            sessionID: firstSessionID,
            engine: engine))

        let secondGeneration = binding.bind(engine: engine, sessionID: secondSessionID)
        XCTAssertFalse(binding.accepts(
            generation: firstGeneration,
            sessionID: firstSessionID,
            engine: engine))
        XCTAssertTrue(binding.accepts(
            generation: secondGeneration,
            sessionID: secondSessionID,
            engine: engine))

        binding.invalidate()
        XCTAssertFalse(binding.accepts(
            generation: secondGeneration,
            sessionID: secondSessionID,
            engine: engine))
    }

    func testBindingRejectsCallbacksFromReplacedEngine() {
        let binding = ASRCallbackBinding()
        let sessionID = UUID()
        let previousEngine = WhisperCppEngine()
        let currentEngine = WhisperCppEngine()

        let generation = binding.bind(engine: previousEngine, sessionID: sessionID)
        _ = binding.bind(engine: currentEngine, sessionID: sessionID)

        XCTAssertFalse(binding.accepts(
            generation: generation,
            sessionID: sessionID,
            engine: previousEngine))
    }
}
