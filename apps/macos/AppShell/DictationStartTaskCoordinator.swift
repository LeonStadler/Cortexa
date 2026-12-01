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

    func cancelTask(for sessionID: UUID) -> Bool {
        guard let task = tasksBySessionID[sessionID] else { return false }
        task.cancel()
        return true
    }

    func waitForTask(for sessionID: UUID) async {
        guard let task = tasksBySessionID[sessionID] else { return }
        await task.value
        removeTask(for: sessionID)
    }

    private func removeTask(for sessionID: UUID) {
        tasksBySessionID[sessionID] = nil
    }
}
