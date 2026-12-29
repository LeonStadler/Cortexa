import Foundation
import SnippetCore

/// Keeps attempt inputs and the stateful snippet matcher bound to one accepted session.
struct ActiveDictationSessionContext {
    let attempt: EffectiveDictationAttempt
    let locale: Locale
    let snippetMatcher: DefaultSnippetMatcher

    var sessionID: UUID {
        attempt.sessionID
    }

    init(attempt: EffectiveDictationAttempt) {
        self.attempt = attempt
        locale = attempt.options.language.locale
        snippetMatcher = DefaultSnippetMatcher(rules: attempt.options.snippetRules)
    }

    func matches(sessionID: UUID) -> Bool {
        self.sessionID == sessionID
    }
}
