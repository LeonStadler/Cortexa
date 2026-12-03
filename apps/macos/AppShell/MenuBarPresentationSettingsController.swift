import Combine
import Foundation

struct MenuBarPresentationSettingsSnapshot: Equatable {
    var showShortcutHints: Bool
    var compactDesign: Bool
}

@MainActor
final class MenuBarPresentationSettingsController: ObservableObject {
    @Published private(set) var settings: MenuBarPresentationSettingsSnapshot

    private let preferencesStore: MacAppPreferencesStore

    init(
        initialSettings: MenuBarPresentationSettingsSnapshot,
        preferencesStore: MacAppPreferencesStore
    ) {
        self.settings = initialSettings
        self.preferencesStore = preferencesStore
    }

    func setShowShortcutHints(_ isEnabled: Bool) {
        var updated = settings
        updated.showShortcutHints = isEnabled
        commit(updated)
    }

    func setCompactDesign(_ isEnabled: Bool) {
        var updated = settings
        updated.compactDesign = isEnabled
        commit(updated)
    }

    private func commit(_ updated: MenuBarPresentationSettingsSnapshot) {
        let previous = settings
        guard previous != updated else { return }
        settings = updated

        if previous.showShortcutHints != updated.showShortcutHints {
            preferencesStore.save(
                updated.showShortcutHints,
                forKey: MacAppPreferencesStore.Keys.showMenuBarShortcutHints)
        }
        if previous.compactDesign != updated.compactDesign {
            preferencesStore.save(
                updated.compactDesign,
                forKey: MacAppPreferencesStore.Keys.compactMenuBarDesign)
        }
    }
}
