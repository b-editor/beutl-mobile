import Foundation
import Security
import Testing
@testable import BeutlMobile

/// An unsigned build (as CI makes with CODE_SIGNING_ALLOWED=NO) has no application identifier, and the Keychain
/// refuses it with errSecMissingEntitlement.
private let keychainIsAvailable: Bool = {
    let probe = KeychainRemoteIdentityStore(service: "net.beditor.beutl-mobile.tests.probe")
    defer { try? probe.delete() }
    do {
        _ = try probe.loadOrCreate()
        return true
    } catch {
        return false
    }
}()

struct RemoteIdentityStoreTests {
    @Test(.enabled(if: keychainIsAvailable, "The Keychain needs a signed build."))
    func keepsOneKeyInTheKeychain() throws {
        let store = KeychainRemoteIdentityStore(service: "net.beditor.beutl-mobile.tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let first = try store.loadOrCreate()
        let second = try store.loadOrCreate()
        #expect(first.publicKey == second.publicKey)

        try store.delete()
        let third = try store.loadOrCreate()
        #expect(third.publicKey != first.publicKey)
    }

    @Test func inMemoryStoreKeepsItsKey() throws {
        let store = InMemoryRemoteIdentityStore()
        #expect(try store.loadOrCreate().publicKey == (try store.loadOrCreate().publicKey))
    }
}
