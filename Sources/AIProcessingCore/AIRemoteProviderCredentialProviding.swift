import Foundation

/// Supplies a remote provider credential at request time without storing it in the provider catalog.
public protocol AIRemoteProviderCredentialProviding: Sendable {
    func hasAPIKey(providerID: String) -> Bool
    func loadAPIKey(providerID: String) -> String?
}
