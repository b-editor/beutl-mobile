import CryptoKit
import Foundation

/// The key exchange. Both sides mix three P-256 agreements, like Noise KK:
/// - `ee` = DH(client ephemeral, host ephemeral) gives forward secrecy,
/// - `es` = DH(client ephemeral, host static): only the real host can compute it,
/// - `se` = DH(client static, host ephemeral): only the real client can compute it.
///
/// A peer that holds neither long-term private key derives different keys, so its first sealed frame fails to open.
/// Mirrors `RemoteHandshake` in b-editor/beutl `src/Beutl.RemoteControl/RemoteHandshake.cs` byte for byte.
enum RemoteHandshake {
    static let nonceLength = 32
    static let info = Data("\(RemoteProtocolConstants.keyLabel) keys".utf8)

    struct ClientState: Sendable {
        let identity: RemoteIdentity
        let host: RemotePublicKey
        let ephemeral: P256.KeyAgreement.PrivateKey
        let ephemeralKey: RemotePublicKey
        let nonce: Data
    }

    /// The material both sides derive, kept apart from the cipher so tests can compare it with the C# vectors.
    struct Secrets: Sendable {
        let ee: Data
        let es: Data
        let se: Data
        let transcript: Data
        /// 64 bytes: client-to-host key, then host-to-client key.
        let keys: Data
    }

    /// `ephemeral` and `nonce` are parameters only so tests can reproduce fixed vectors.
    static func createHello(
        identity: RemoteIdentity, host: RemotePublicKey,
        ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(),
        nonce: Data = randomNonce()
    ) -> (hello: RemoteHelloFrame, state: ClientState) {
        let ephemeralKey = RemotePublicKey(ephemeral.publicKey)
        let hello = RemoteHelloFrame(
            version: RemoteProtocolConstants.wireVersion, from: identity.publicKey.value, to: host.value,
            ephemeral: ephemeralKey.value, nonce: Base64URL.encode(nonce))
        return (hello, ClientState(identity: identity, host: host, ephemeral: ephemeral, ephemeralKey: ephemeralKey, nonce: nonce))
    }

    static func completeClient(_ state: ClientState, welcome: RemoteWelcomeFrame) throws -> RemoteCipher {
        try RemoteCipher(secrets: clientSecrets(state, welcome: welcome), isHost: false)
    }

    static func clientSecrets(_ state: ClientState, welcome: RemoteWelcomeFrame) throws -> Secrets {
        guard let hostEphemeral = RemotePublicKey(welcome.ephemeral), let hostNonce = readNonce(welcome.nonce) else {
            throw RemoteProtocolError("The welcome is malformed.")
        }
        let ee = try RemoteIdentity.agree(state.ephemeral, hostEphemeral)
        let es = try RemoteIdentity.agree(state.ephemeral, state.host)
        let se = try state.identity.agree(with: hostEphemeral)
        let transcript = transcript(
            clientStatic: state.identity.publicKey, hostStatic: state.host, clientEphemeral: state.ephemeralKey,
            hostEphemeral: hostEphemeral, clientNonce: state.nonce, hostNonce: hostNonce)
        return Secrets(ee: ee, es: es, se: se, transcript: transcript, keys: deriveKeys(transcript: transcript, ee: ee, es: es, se: se))
    }

    /// The host's side, for tests and fake hosts. The caller has checked the version, the host key and trust.
    static func acceptHello(
        host: RemoteIdentity, client: RemotePublicKey, hello: RemoteHelloFrame,
        ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(),
        nonce: Data = randomNonce()
    ) throws -> (welcome: RemoteWelcomeFrame, cipher: RemoteCipher) {
        guard let clientEphemeral = RemotePublicKey(hello.ephemeral), let clientNonce = readNonce(hello.nonce) else {
            throw RemoteProtocolError("The hello is malformed.")
        }
        let ephemeralKey = RemotePublicKey(ephemeral.publicKey)
        let ee = try RemoteIdentity.agree(ephemeral, clientEphemeral)
        let es = try host.agree(with: clientEphemeral)
        let se = try RemoteIdentity.agree(ephemeral, client)
        let transcript = transcript(
            clientStatic: client, hostStatic: host.publicKey, clientEphemeral: clientEphemeral,
            hostEphemeral: ephemeralKey, clientNonce: clientNonce, hostNonce: nonce)
        let secrets = Secrets(ee: ee, es: es, se: se, transcript: transcript, keys: deriveKeys(transcript: transcript, ee: ee, es: es, se: se))
        let welcome = RemoteWelcomeFrame(ephemeral: ephemeralKey.value, nonce: Base64URL.encode(nonce))
        return (welcome, try RemoteCipher(secrets: secrets, isHost: true))
    }

    static func randomNonce() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func readNonce(_ text: String) -> Data? {
        guard text.utf8.count == 43, let nonce = Base64URL.decode(text), nonce.count == nonceLength else { return nil }
        return nonce
    }

    /// SHA-256 over the label, a zero byte, then every public value in a fixed order.
    static func transcript(
        clientStatic: RemotePublicKey, hostStatic: RemotePublicKey, clientEphemeral: RemotePublicKey,
        hostEphemeral: RemotePublicKey, clientNonce: Data, hostNonce: Data
    ) -> Data {
        var hash = SHA256()
        hash.update(data: Data(RemoteProtocolConstants.keyLabel.utf8))
        hash.update(data: Data([0]))
        hash.update(data: clientStatic.point)
        hash.update(data: hostStatic.point)
        hash.update(data: clientEphemeral.point)
        hash.update(data: hostEphemeral.point)
        hash.update(data: clientNonce)
        hash.update(data: hostNonce)
        return Data(hash.finalize())
    }

    /// HKDF-SHA256 over `ee || es || se`, salted with the transcript: 32 bytes for client-to-host frames, then 32 for
    /// host-to-client frames.
    static func deriveKeys(transcript: Data, ee: Data, es: Data, se: Data) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ee + es + se), salt: transcript, info: info, outputByteCount: 64
        ).withUnsafeBytes { Data($0) }
    }
}

/// AES-256-GCM with a 16-byte tag. The 12-byte nonce is four zero bytes then the frame counter as a big-endian 64-bit
/// integer; the associated data is the handshake transcript, which ties every frame to this connection.
struct RemoteCipher: Sendable {
    var sealer: Sealer
    var opener: Opener

    init(secrets: RemoteHandshake.Secrets, isHost: Bool) throws {
        let clientToHost = SymmetricKey(data: secrets.keys.prefix(32))
        let hostToClient = SymmetricKey(data: secrets.keys.suffix(32))
        sealer = Sealer(key: isHost ? hostToClient : clientToHost, transcript: secrets.transcript)
        opener = Opener(key: isHost ? clientToHost : hostToClient, transcript: secrets.transcript)
    }

    /// Seals frames in one direction. Its counter starts at 0 and increases by one per frame.
    struct Sealer: Sendable {
        let key: SymmetricKey
        let transcript: Data
        private(set) var counter: Int64 = 0

        init(key: SymmetricKey, transcript: Data) {
            self.key = key
            self.transcript = transcript
        }

        mutating func seal(_ plaintext: Data) throws -> RemoteSealedFrame {
            let box = try AES.GCM.seal(plaintext, using: key, nonce: RemoteCipher.nonce(counter), authenticating: transcript)
            let frame = RemoteSealedFrame(counter: Int(counter), data: Base64URL.encode(box.ciphertext + box.tag))
            counter += 1
            return frame
        }

        mutating func seal(_ message: RemoteSessionMessage) throws -> RemoteSealedFrame {
            try seal(RemoteWire.encode(message))
        }
    }

    /// Opens frames in the other direction. It accepts only the next counter, which refuses replayed, reordered and
    /// skipped frames, and a frame that fails authentication.
    struct Opener: Sendable {
        let key: SymmetricKey
        let transcript: Data
        private(set) var counter: Int64 = 0

        init(key: SymmetricKey, transcript: Data) {
            self.key = key
            self.transcript = transcript
        }

        mutating func open(_ frame: RemoteSealedFrame) throws -> Data {
            guard Int64(frame.counter) == counter else {
                throw RemoteProtocolError("Expected sealed frame \(counter), got \(frame.counter).")
            }
            guard let input = Base64URL.decode(frame.data) else { throw RemoteProtocolError("A sealed frame is not base64url.") }
            guard input.count >= 16 else { throw RemoteProtocolError("A sealed frame is too short.") }
            let plaintext: Data
            do {
                let box = try AES.GCM.SealedBox(
                    nonce: RemoteCipher.nonce(counter), ciphertext: input.dropLast(16), tag: input.suffix(16))
                plaintext = try AES.GCM.open(box, using: key, authenticating: transcript)
            } catch {
                throw RemoteProtocolError("A sealed frame failed authentication.")
            }
            counter += 1
            return plaintext
        }

        mutating func openMessage(_ frame: RemoteSealedFrame) throws -> RemoteSessionMessage {
            let plaintext = try open(frame)
            do {
                return try RemoteWire.decoder.decode(RemoteSessionMessage.self, from: plaintext)
            } catch {
                throw RemoteProtocolError("A sealed frame holds an unknown message.")
            }
        }
    }

    static func nonce(_ counter: Int64) -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: UInt64(bitPattern: counter).bigEndian) { bytes.append(contentsOf: $0) }
        // A 12-byte value is always a valid GCM nonce.
        return try! AES.GCM.Nonce(data: bytes)
    }
}

/// JSON coding for frames and session messages.
enum RemoteWire {
    static let decoder = JSONDecoder()

    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(value)
    }

    static func encodeText(_ value: some Encodable) throws -> String {
        String(decoding: try encode(value), as: UTF8.self)
    }

    static func decodeFrame(_ text: String) throws -> RemoteFrame {
        do {
            return try decoder.decode(RemoteFrame.self, from: Data(text.utf8))
        } catch {
            throw RemoteProtocolError("A frame is malformed.")
        }
    }
}
