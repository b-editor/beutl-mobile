import Foundation

/// The tokens of a signed-in account. Access tokens are DPoP-bound: they are useless without the
/// device's proof key, which ``ProofKey`` keeps.
struct Credentials: Codable, Sendable, Equatable {
    var accessToken: String
    var refreshToken: String
    /// When the access token stops working, with a margin taken off.
    var expiresAt: Date

    func isExpired(at now: Date) -> Bool { now >= expiresAt }
}

/// Saves the account's tokens in a ``SecureStore`` (the Keychain in the app). They are never written elsewhere.
struct TokenStore: Sendable {
    static let key = "credentials"

    var store: any SecureStore

    func load() -> Credentials? {
        guard let data = try? store.data(for: Self.key) else { return nil }
        // Unreadable saved tokens (an older format, say) only mean the user signs in again.
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    func save(_ credentials: Credentials) throws {
        try store.set(JSONEncoder().encode(credentials), for: Self.key)
    }

    func clear() throws {
        try store.remove(Self.key)
    }
}
