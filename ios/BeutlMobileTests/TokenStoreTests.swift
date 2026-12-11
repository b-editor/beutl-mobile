import Foundation
import Testing
@testable import BeutlMobile

struct TokenStoreTests {
    private let credentials = Credentials(
        accessToken: "access", refreshToken: "refresh", expiresAt: Date(timeIntervalSince1970: 1_800_000_000))

    @Test func savesLoadsAndClearsCredentials() throws {
        let tokens = TokenStore(store: InMemorySecureStore())
        #expect(tokens.load() == nil)
        try tokens.save(credentials)
        #expect(tokens.load() == credentials)
        try tokens.clear()
        #expect(tokens.load() == nil)
    }

    @Test func treatsUnreadableSavedTokensAsSignedOut() throws {
        let store = InMemorySecureStore()
        try store.set(Data("not json".utf8), for: TokenStore.key)
        #expect(TokenStore(store: store).load() == nil)
    }

    /// Unsigned test builds (`CODE_SIGNING_ALLOWED=NO`, as CI builds them) have no Keychain access.
    static let keychainAvailable: Bool = {
        let store = KeychainStore(service: "net.beditor.beutl-mobile.tests.probe")
        do {
            try store.remove("probe")
            return true
        } catch {
            return false
        }
    }()

    @Test(.enabled(if: keychainAvailable, "The Keychain needs a signed build"))
    func roundTripsThroughTheKeychain() throws {
        let store = KeychainStore(service: "net.beditor.beutl-mobile.tests.\(UUID().uuidString)")
        let tokens = TokenStore(store: store)
        defer { try? tokens.clear() }
        try tokens.save(credentials)
        var newer = credentials
        newer.accessToken = "access-2"
        try tokens.save(newer)
        #expect(tokens.load() == newer)
        try tokens.clear()
        #expect(tokens.load() == nil)
        // Removing what is not there is not an error.
        try tokens.clear()
    }

    @Test func keepsTheProofKeyWithItsThumbprint() throws {
        let store = InMemorySecureStore()
        let key = try ProofKey.create(useSecureEnclave: false)
        try key.save(to: store)
        #expect(try ProofKey.load(from: store)?.thumbprint == key.thumbprint)
        try ProofKey.remove(from: store)
        #expect(try ProofKey.load(from: store) == nil)
    }
}
