import Foundation
import JobPersistence

/// Owns the construction and reuse of the SQLite job repository connection.
final class SQLiteDictationJobRepositoryProvider: DictationJobRepositoryProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let databaseURL: URL
    private var repository: (any DictationJobRepository)?

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    func openRepository() throws -> any DictationJobRepository {
        if let repository = withLock({ repository }) { return repository }
        let openedRepository = try SQLiteDictationJobRepository(databaseURL: databaseURL)
        return withLock {
            if let repository { return repository }
            repository = openedRepository
            return openedRepository
        }
    }

    private func withLock<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}
