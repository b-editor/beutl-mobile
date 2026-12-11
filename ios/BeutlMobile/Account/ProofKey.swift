import CryptoKit
import Foundation

/// The P-256 key that DPoP-binds this device's tokens (RFC 9449).
///
/// It lives in the Secure Enclave where there is one, and in software elsewhere (the simulator).
/// Either way only its saved form is kept, in the Keychain; a Secure Enclave key's saved form can
/// only be used by this device's Secure Enclave.
struct ProofKey: Sendable {
    private enum Backing: Sendable {
        case secureEnclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)
    }

    static let storeKey = "dpop-key"
    private static let enclavePrefix = Data("se:".utf8)
    private static let softwarePrefix = Data("sw:".utf8)

    private let backing: Backing

    private init(_ backing: Backing) { self.backing = backing }

    /// A new key, in the Secure Enclave when the device has one.
    static func create(useSecureEnclave: Bool = SecureEnclave.isAvailable) throws -> ProofKey {
        if useSecureEnclave {
            return ProofKey(.secureEnclave(try SecureEnclave.P256.Signing.PrivateKey()))
        }
        return ProofKey(.software(P256.Signing.PrivateKey()))
    }

    /// For tests: a software key from its raw 32-byte scalar.
    static func software(rawRepresentation: Data) throws -> ProofKey {
        ProofKey(.software(try P256.Signing.PrivateKey(rawRepresentation: rawRepresentation)))
    }

    static func load(from store: any SecureStore) throws -> ProofKey? {
        guard let data = try store.data(for: storeKey) else { return nil }
        if data.starts(with: enclavePrefix) {
            return ProofKey(.secureEnclave(
                try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data.dropFirst(enclavePrefix.count))))
        }
        if data.starts(with: softwarePrefix) {
            return ProofKey(.software(
                try P256.Signing.PrivateKey(rawRepresentation: data.dropFirst(softwarePrefix.count))))
        }
        return nil
    }

    func save(to store: any SecureStore) throws {
        switch backing {
        case .secureEnclave(let key): try store.set(Self.enclavePrefix + key.dataRepresentation, for: Self.storeKey)
        case .software(let key): try store.set(Self.softwarePrefix + key.rawRepresentation, for: Self.storeKey)
        }
    }

    static func remove(from store: any SecureStore) throws {
        try store.remove(storeKey)
    }

    var publicKey: P256.Signing.PublicKey {
        switch backing {
        case .secureEnclave(let key): key.publicKey
        case .software(let key): key.publicKey
        }
    }

    /// The public key as a JWK with only the members RFC 7638 requires, in lexicographic order.
    var jwk: String {
        let point = publicKey.x963Representation
        let x = point.dropFirst().prefix(32)
        let y = point.dropFirst(33)
        return #"{"crv":"P-256","kty":"EC","x":"\#(Data(x).base64URLEncoded)","y":"\#(Data(y).base64URLEncoded)"}"#
    }

    /// The JWK thumbprint (RFC 7638), sent as `dpop_jkt` when signing in.
    var thumbprint: String { Data(SHA256.hash(data: Data(jwk.utf8))).base64URLEncoded }

    /// A DPoP proof for one request. `accessToken` is set for resource requests and left out for token requests.
    func proof(method: String, url: URL, accessToken: String? = nil, now: Date = .now, id: UUID = UUID()) throws
        -> String
    {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        let target = components?.url?.absoluteString ?? url.absoluteString

        let header = #"{"typ":"dpop+jwt","alg":"ES256","jwk":\#(jwk)}"#
        var claims: [String: any Sendable] = [
            "htm": method,
            "htu": target,
            "iat": Int(now.timeIntervalSince1970),
            "jti": id.uuidString.lowercased(),
        ]
        if let accessToken {
            claims["ath"] = Data(SHA256.hash(data: Data(accessToken.utf8))).base64URLEncoded
        }
        let payload = try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys, .withoutEscapingSlashes])
        let input = Data(header.utf8).base64URLEncoded + "." + payload.base64URLEncoded
        return input + "." + (try sign(Data(input.utf8))).base64URLEncoded
    }

    private func sign(_ data: Data) throws -> Data {
        switch backing {
        case .secureEnclave(let key): try key.signature(for: data).rawRepresentation
        case .software(let key): try key.signature(for: data).rawRepresentation
        }
    }
}
