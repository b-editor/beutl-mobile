import CryptoKit
import Foundation

/// A device's public key: a P-256 point in uncompressed SEC1 form (`0x04 || X || Y`), written as unpadded base64url.
/// The same key identifies a device and takes part in every key agreement with it.
struct RemotePublicKey: Hashable, Sendable, CustomStringConvertible {
    static let pointLength = 65

    /// The 65-byte point.
    let point: Data
    /// The base64url text sent on the wire.
    let value: String
    /// SHA-256 of the point in base64url: what the relay addresses and what a person compares when approving.
    let fingerprint: String
    let key: P256.KeyAgreement.PublicKey

    /// Parses the wire text. Returns nil unless it is exactly a valid P-256 point: a point that is not on the curve
    /// could leak the private key through the shared secret.
    init?(_ value: String) {
        guard value.utf8.count == 87, let point = Base64URL.decode(value) else { return nil }
        self.init(point: point)
    }

    init?(point: Data) {
        guard point.count == Self.pointLength, point.first == 0x04,
              Self.isBelowPrime(point.dropFirst().prefix(32)), Self.isBelowPrime(point.suffix(32)),
              let key = try? P256.KeyAgreement.PublicKey(x963Representation: point)
        else { return nil }
        self.init(key: key, point: Data(point))
    }

    init(_ key: P256.KeyAgreement.PublicKey) {
        self.init(key: key, point: key.x963Representation)
    }

    private init(key: P256.KeyAgreement.PublicKey, point: Data) {
        self.key = key
        self.point = point
        value = Base64URL.encode(point)
        fingerprint = Base64URL.encode(Data(SHA256.hash(data: point)))
    }

    var description: String { value }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.point == rhs.point }

    func hash(into hasher: inout Hasher) { hasher.combine(point) }

    // p = 2^256 - 2^224 + 2^192 + 2^96 - 1 (SEC 2, secp256r1). CryptoKit checks the curve equation; this keeps a
    // coordinate from naming the same field element as a smaller one.
    private static let prime: [UInt8] = [
        0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
    ]

    private static func isBelowPrime(_ coordinate: Data) -> Bool {
        for (byte, limit) in zip(coordinate, prime) where byte != limit {
            return byte < limit
        }
        return false
    }
}

/// This device's long-term key pair. The private key never leaves the device; `RemoteIdentityStore` keeps it in the
/// Keychain.
struct RemoteIdentity: Sendable {
    let privateKey: P256.KeyAgreement.PrivateKey
    let publicKey: RemotePublicKey

    init(privateKey: P256.KeyAgreement.PrivateKey) {
        self.privateKey = privateKey
        publicKey = RemotePublicKey(privateKey.publicKey)
    }

    static func generate() -> RemoteIdentity {
        RemoteIdentity(privateKey: P256.KeyAgreement.PrivateKey())
    }

    /// The raw 32-byte X coordinate of the shared point, as every platform's ECDH returns it.
    func agree(with other: RemotePublicKey) throws -> Data {
        try RemoteIdentity.agree(privateKey, other)
    }

    static func agree(_ own: P256.KeyAgreement.PrivateKey, _ other: RemotePublicKey) throws -> Data {
        try own.sharedSecretFromKeyAgreement(with: other.key).withUnsafeBytes { Data($0) }
    }
}
