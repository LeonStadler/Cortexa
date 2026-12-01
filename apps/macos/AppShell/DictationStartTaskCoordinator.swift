import Foundation

actor DictationStartTaskCoordinator {
    private var tasksBySessionID: [UUID: Task<Void, Never>] = [:]

    func register(_ task: Task<Void, Never>, for sessionID: UUID) {
        tasksBySessionID[sessionID] = task
        Task { [weak self] in
            await task.value
            await self?.removeTask(for: sessionID)
        }
    }

    func task(for sessionID: UUID) -> Task<Void, Never>? {
        tasksBySessionID[sessionID]
    }

    func cancelTask(for sessionID: UUID) -> Task<Void, Never>? {
        let task = tasksBySessionID[sessionID]
        task?.cancel()
        return task
    }

    private func removeTask(for sessionID: UUID) {
        tasksBySessionID[sessionID] = nil
    }
}
