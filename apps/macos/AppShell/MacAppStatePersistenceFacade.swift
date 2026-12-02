import Foundation

@MainActor
final class MacAppStatePersistenceFacade {
    private let loadSnippetsBlock: () -> Void
    private let persistSnippetsBlock: () -> Void
    private let loadHistoryBlock: () -> Void

    init(
        loadSnippets: @escaping () -> Void,
        persistSnippets: @escaping () -> Void,
        loadHistory: @escaping () -> Void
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

    func loadHistory() {
        loadHistoryBlock()
    }
}

extension MacAppState {
    func loadSnippets() {
        persistenceFacade.loadSnippets()
    }

    func persistSnippets() {
        persistenceFacade.persistSnippets()
    }

    func loadHistory() {
        persistenceFacade.loadHistory()
    }
}
