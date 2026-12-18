import Foundation

/// Builds an immutable start-options snapshot from current app settings and synchronous context sources.
@MainActor
struct DictationStartOptionsProvider {
    typealias SettingsSnapshot = () -> SessionConfigurationSettingsSnapshot
    typealias FocusedContextText = (Int) -> String?
    typealias DictionaryHintPrompt = () -> String?

    private let settingsSnapshot: SettingsSnapshot
    private let focusedContextText: FocusedContextText
    private let dictionaryHintPrompt: DictionaryHintPrompt
    private let inputFactory = SessionConfigurationInputFactory()
    private let configurationBuilder = SessionConfigurationBuilder()

    init(
        settingsSnapshot: @escaping SettingsSnapshot,
        focusedContextText: @escaping FocusedContextText,
        dictionaryHintPrompt: @escaping DictionaryHintPrompt
    ) {
        self.settingsSnapshot = settingsSnapshot
        self.focusedContextText = focusedContextText
        self.dictionaryHintPrompt = dictionaryHintPrompt
    }

    func sessionConfigurationInput() -> SessionConfigurationInput {
        inputFactory.make(
            from: settingsSnapshot(),
            focusedContextText: focusedContextText,
            dictionaryHintPrompt: dictionaryHintPrompt)
    }

    func currentReprocessingOptions() -> DictationStartOptions {
        configurationBuilder.build(from: inputFactory.make(
            from: settingsSnapshot(),
            focusedContextText: { _ in nil },
            dictionaryHintPrompt: dictionaryHintPrompt))
    }

    func currentStartOptions() -> DictationStartOptions {
        configurationBuilder.build(from: sessionConfigurationInput())
    }
}
