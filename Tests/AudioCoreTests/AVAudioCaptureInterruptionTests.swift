#if canImport(AVFoundation)
import ASRCore
import Foundation
import XCTest
@testable import AudioCore

final class AVAudioCaptureInterruptionTests: XCTestCase {
    func testQueuedInterruptionKeepsOriginalHandlerAfterReplacement() async {
        let queue = DispatchQueue(label: "test.capture.interruption")
        let gate = DispatchSemaphore(value: 0)
        queue.async { gate.wait() }
        let service = AVAudioCaptureService(callbackQueue: queue)
        let original = expectation(description: "original handler")
        let replacement = expectation(description: "replacement must not receive old event")
        replacement.isInverted = true
        service.onInterruption = { _ in original.fulfill() }
        service.deliverInterruption("test")
        service.onInterruption = { _ in replacement.fulfill() }
        gate.signal()
        await fulfillment(of: [original, replacement], timeout: 0.2)
    }
}
#endif
