import Foundation

struct LiveInsertionRequest: Equatable, Sendable {
    let generation: UInt64
    let sequence: UInt64
    let text: String
}

struct LiveInsertionResult: Equatable, Sendable {
    let generation: UInt64
    let sequence: UInt64
    let text: String
}

struct LiveInsertionVersion: Equatable, Sendable {
    let generation: UInt64
    let sequence: UInt64

    func accepts(_ result: LiveInsertionResult) -> Bool {
        generation == result.generation && sequence == result.sequence
    }
}

actor LiveInsertionCoordinator {
    typealias Processor = @Sendable (LiveInsertionRequest) async -> LiveInsertionResult
    typealias Delivery = @Sendable (LiveInsertionResult) async -> Void

    private let process: Processor
    private let deliver: Delivery
    private var generation: UInt64?
    private var latestSequence: UInt64?
    private var pendingRequest: LiveInsertionRequest?
    private var workerTask: Task<Void, Never>?
    private var processingTask: Task<LiveInsertionResult, Never>?

    init(process: @escaping Processor, deliver: @escaping Delivery) {
        self.process = process
        self.deliver = deliver
    }

    func submit(_ request: LiveInsertionRequest) {
        if let generation, request.generation < generation { return }
        if generation != request.generation {
            processingTask?.cancel()
            processingTask = nil
            workerTask?.cancel()
            workerTask = nil
            pendingRequest = nil
            latestSequence = nil
            generation = request.generation
        }
        guard latestSequence.map({ request.sequence > $0 }) ?? true else { return }
        latestSequence = request.sequence
        pendingRequest = request
        processingTask?.cancel()
        guard workerTask == nil else { return }
        workerTask = Task { await drain(generation: request.generation) }
    }

    func waitUntilIdle(generation expectedGeneration: UInt64) async {
        guard generation == expectedGeneration else { return }
        let currentTask = workerTask
        await currentTask?.value
    }

    /// Rejects submissions from earlier sessions and cancels their in-flight work.
    /// A newer session may already have reached the actor before this notification.
    func invalidate(before minimumGeneration: UInt64) {
        if let generation, generation >= minimumGeneration { return }
        processingTask?.cancel()
        processingTask = nil
        workerTask?.cancel()
        workerTask = nil
        pendingRequest = nil
        latestSequence = nil
        generation = minimumGeneration
    }

    private func drain(generation expectedGeneration: UInt64) async {
        while !Task.isCancelled, generation == expectedGeneration {
            guard let request = pendingRequest else {
                workerTask = nil
                return
            }
            pendingRequest = nil

            let task = Task { await process(request) }
            processingTask = task
            let result = await task.value
            guard !Task.isCancelled, generation == expectedGeneration else { return }
            processingTask = nil
            guard pendingRequest == nil else { continue }
            await deliver(result)
        }
        if generation == expectedGeneration {
            workerTask = nil
        }
    }
}
