import CryptoKit
import Foundation
import Security
import Synchronization

/// Where this device's key pair lives.
protocol RemoteIdentityStore: Sendable {
    /// Returns the stored identity, creating and storing one the first time.
    func loadOrCreate() throws -> RemoteIdentity
    func delete() throws
}

struct RemoteKeychainError: Error, Equatable, Sendable {
    let status: OSStatus
}

/// Keeps the private key in the Keychain for this device only: it is not synced to iCloud Keychain and not restored
/// to another device from a backup, so each device has its own key, as the desktop's trust list expects. A reinstall on
/// the same device keeps the key on purpose, so the desktop keeps trusting the phone; the desktop can revoke it. It
/// stays readable after the first unlock so a reconnect in the background works.
struct KeychainRemoteIdentityStore: RemoteIdentityStore {
    var service = "net.beditor.beutl-mobile.remote-control"
    var account = "device-key"

    func loadOrCreate() throws -> RemoteIdentity {
        if let identity = try load() { return identity }
        let identity = RemoteIdentity.generate()
        var attributes = baseQuery
        attributes[kSecValueData as String] = identity.privateKey.rawRepresentation
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return identity
        case errSecDuplicateItem:
            // Another caller stored one first; use that one so both agree.
            guard let stored = try load() else { throw RemoteKeychainError(status: status) }
            return stored
        default:
            throw RemoteKeychainError(status: status)
        }
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RemoteKeychainError(status: status) }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private func load() throws -> RemoteIdentity? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw RemoteKeychainError(status: errSecDecode) }
            do {
                return RemoteIdentity(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: data))
            } catch {
                throw RemoteKeychainError(status: errSecDecode)
            }
        case errSecItemNotFound:
            return nil
        default:
            throw RemoteKeychainError(status: status)
        }
    }
}

/// Keeps the identity in memory, for tests and previews.
final class InMemoryRemoteIdentityStore: RemoteIdentityStore {
    private let identity: Mutex<RemoteIdentity?>

    init(_ identity: RemoteIdentity? = nil) {
        self.identity = Mutex(identity)
    }

    func loadOrCreate() throws -> RemoteIdentity {
        identity.withLock { stored in
            if let stored { return stored }
            let created = RemoteIdentity.generate()
            stored = created
            return created
        }
    }

    func delete() throws {
        identity.withLock { $0 = nil }
    }
}
