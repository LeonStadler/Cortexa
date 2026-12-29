import Foundation

@MainActor
final class MacAppStatePersistenceFacade {
    private let loadSnippetsBlock: () -> Void
    private let persistSnippetsBlock: () -> Void
    private let loadHistoryBlock: () async -> Void

    init(
        loadSnippets: @escaping () -> Void,
        persistSnippets: @escaping () -> Void,
        loadHistory: @escaping () async -> Void
    ) {
        self.loadSnippetsBlock = loadSnippets
        self.persistSnippetsBlock = persistSnippets
        self.loadHistoryBlock = loadHistory
    }

    func loadSnippets() {
        loadSnippetsBlock()
    }

    func persistSnippets() {
        persistSnippetsBlock()
    }

    func loadHistory() async {
        await loadHistoryBlock()
    }
}

extension MacAppState {
    func loadSnippets() {
        persistenceFacade.loadSnippets()
    }

    func persistSnippets() {
        persistenceFacade.persistSnippets()
    }

    func loadHistory() async {
        await persistenceFacade.loadHistory()
    }
}
