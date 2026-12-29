import Foundation

/// Merkt sich vom Nutzer entfernte optionale Speech-Modelle, damit sie nicht erneut aus dem App-Bundle synchronisiert werden.
public final class VoiceModelSuppressionStore: @unchecked Sendable {
    public static let shared = VoiceModelSuppressionStore()
    // Multiple store instances can address the same defaults domain.
    private static let mutationLock = NSLock()

    private let defaults: UserDefaults
    private let key = "wispr.voiceModels.suppressedFileNames"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func suppressedFileNames() -> Set<String> {
        Self.mutationLock.withLock { readSuppressedFileNames() }
    }

    public func suppress(_ fileName: String) {
        Self.mutationLock.withLock {
            var names = readSuppressedFileNames()
            names.insert(fileName)
            defaults.set(Array(names).sorted(), forKey: key)
        }
    }

    public func clearSuppression(for fileName: String) {
        Self.mutationLock.withLock {
            var names = readSuppressedFileNames()
            names.remove(fileName)
            if names.isEmpty {
                defaults.removeObject(forKey: key)
            } else {
                defaults.set(Array(names).sorted(), forKey: key)
            }
        }
    }

    private func readSuppressedFileNames() -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }
}
