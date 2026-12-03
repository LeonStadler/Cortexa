import Foundation

enum AudioRetentionPolicy: String, CaseIterable, Identifiable, Sendable {
    case immediately
    case sevenDays
    case thirtyDays
    case forever

    var id: String { rawValue }

    func retainsAudio(completedAt completionDate: Date, now: Date) -> Bool {
        switch self {
        case .immediately:
            return false
        case .sevenDays:
            return now.timeIntervalSince(completionDate) < 7 * 24 * 60 * 60
        case .thirtyDays:
            return now.timeIntervalSince(completionDate) < 30 * 24 * 60 * 60
        case .forever:
            return true
        }
    }

    func localizedDisplayName(interfaceLanguageCode: String) -> String {
        switch (interfaceLanguageCode, self) {
        case ("en", .immediately): return "After processing"
        case ("en", .sevenDays): return "7 days"
        case ("en", .thirtyDays): return "30 days"
        case ("en", .forever): return "Forever"
        case (_, .immediately): return "Nach der Verarbeitung"
        case (_, .sevenDays): return "7 Tage"
        case (_, .thirtyDays): return "30 Tage"
        case (_, .forever): return "Für immer"
        }
    }
}
