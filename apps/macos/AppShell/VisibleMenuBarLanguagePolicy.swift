import ASRCore

enum VisibleMenuBarLanguagePolicy {
    static func normalize(_ selectedCodes: [String]) -> [String] {
        let allowedCodes = DictationLanguage.allCases
            .filter { $0 != .auto }
            .map(\.rawValue)
        let allowedCodeSet = Set(allowedCodes)
        let filteredCodes = selectedCodes.filter { allowedCodeSet.contains($0) }
        return filteredCodes.isEmpty ? allowedCodes : filteredCodes
    }
}
