import Combine
import Foundation

struct DataRetentionSettingsSnapshot: Equatable {
    var historyRetentionPolicy: HistoryRetentionPolicy
    var audioRetentionPolicy: AudioRetentionPolicy
}

extension DataRetentionSettingsSnapshot {
    init(preferences: MacAppPreferencesSnapshot) {
        self.init(
            historyRetentionPolicy: preferences.historyRetentionPolicy,
            audioRetentionPolicy: preferences.audioRetentionPolicy)
    }
}

struct DataRetentionSettingsOperations {
    let pruneHistory: @MainActor () -> Void
    let setAudioRetentionPolicy: @MainActor (AudioRetentionPolicy) -> Void
}

@MainActor
final class DataRetentionSettingsController: ObservableObject {
    @Published private(set) var settings: DataRetentionSettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore
    private let operations: DataRetentionSettingsOperations

    init(
        initialSettings: DataRetentionSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore,
        operations: DataRetentionSettingsOperations
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
        self.operations = operations
    }

    func setHistoryRetentionPolicy(_ policy: HistoryRetentionPolicy) {
        var updated = settings
        updated.historyRetentionPolicy = policy
        commit(updated)
    }

    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        var updated = settings
        updated.audioRetentionPolicy = policy
        commit(updated)
    }

    private func commit(_ updated: DataRetentionSettingsSnapshot) {
        let previous = settings
        guard previous != updated else { return }
        settings = updated

        if previous.historyRetentionPolicy != updated.historyRetentionPolicy {
            preferencesStore.save(
                updated.historyRetentionPolicy.rawValue,
                forKey: MacAppPreferencesStore.Keys.historyRetentionPolicy)
            operations.pruneHistory()
        }
        if previous.audioRetentionPolicy != updated.audioRetentionPolicy {
            preferencesStore.save(
                updated.audioRetentionPolicy.rawValue,
                forKey: MacAppPreferencesStore.Keys.audioRetentionPolicy)
            operations.setAudioRetentionPolicy(updated.audioRetentionPolicy)
        }
    }
}
