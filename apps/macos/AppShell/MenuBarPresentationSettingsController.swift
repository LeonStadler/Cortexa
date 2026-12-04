import ASRCore
import Combine
import Foundation

struct MenuBarPresentationSettingsSnapshot: Equatable {
    var showShortcutHints: Bool
    var compactDesign: Bool
    var visibleLanguages: [String]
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

    func setVisibleLanguages(_ languages: [String]) {
        var updated = settings
        updated.visibleLanguages = VisibleMenuBarLanguagePolicy.normalize(languages)
        commit(updated)
    }

    func toggleVisibleLanguage(_ language: DictationLanguage) {
        guard language != .auto else { return }
        var languages = settings.visibleLanguages
        if languages.contains(language.rawValue) {
            languages.removeAll { $0 == language.rawValue }
        } else {
            languages.append(language.rawValue)
        }
        setVisibleLanguages(languages)
    }

    func normalizeVisibleLanguages() {
        setVisibleLanguages(settings.visibleLanguages)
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
        if previous.visibleLanguages != updated.visibleLanguages {
            preferencesStore.save(
                updated.visibleLanguages,
                forKey: MacAppPreferencesStore.Keys.visibleMenuBarLanguages)
        }
    }
}
