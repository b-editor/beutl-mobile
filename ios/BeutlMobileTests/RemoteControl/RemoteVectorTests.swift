import CryptoKit
import Foundation
import Testing
@testable import BeutlMobile

/// Checks the Swift implementation against vectors written by the C# reference implementation
/// (b-editor/beutl `src/Beutl.RemoteControl`, generator in `scripts/remote-control-vectors`).
struct RemoteVectorTests {
    struct KeyVector: Decodable {
        let privateKey: String
        let publicKey: String
        let fingerprint: String
        let pkcs8: String?

        func identity() throws -> RemoteIdentity {
            RemoteIdentity(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: #require(Base64URL.decode(privateKey))))
        }
    }

    struct SealedVector: Decodable {
        let message: String
        let frame: String
    }

    struct HandshakeVector: Decodable {
        let clientStatic: KeyVector
        let hostStatic: KeyVector
        let clientEphemeral: KeyVector
        let hostEphemeral: KeyVector
        let clientNonce: String
        let hostNonce: String
        let hello: String
        let welcome: String
        let ee: String
        let es: String
        let se: String
        let transcript: String
        let keys: String
        let clientToHost: [SealedVector]
        let hostToClient: [SealedVector]
    }

    struct Vectors: Decodable {
        let keys: [KeyVector]
        let invalidPublicKeys: [String]
        let handshake: HandshakeVector
    }

    private final class BundleToken {}

    static let vectors: Vectors = {
        let url = Bundle(for: BundleToken.self).url(forResource: "remote-control-vectors", withExtension: "json")!
        return try! JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }()

    private var handshake: HandshakeVector { Self.vectors.handshake }

    private func bytes(_ text: String) throws -> Data { try #require(Base64URL.decode(text)) }

    private func frame(_ text: String) throws -> RemoteSealedFrame {
        guard case .sealed(let frame) = try RemoteWire.decodeFrame(text) else { throw RemoteProtocolError("not sealed") }
        return frame
    }

    /// The client's and host's ciphers for the vector handshake, built the way each side builds its own.
    private func ciphers() throws -> (client: RemoteCipher, host: RemoteCipher) {
        let clientIdentity = try handshake.clientStatic.identity()
        let hostIdentity = try handshake.hostStatic.identity()
        let (hello, state) = RemoteHandshake.createHello(
            identity: clientIdentity, host: hostIdentity.publicKey,
            ephemeral: try handshake.clientEphemeral.identity().privateKey, nonce: try bytes(handshake.clientNonce))
        let (welcome, host) = try RemoteHandshake.acceptHello(
            host: hostIdentity, client: clientIdentity.publicKey, hello: hello,
            ephemeral: try handshake.hostEphemeral.identity().privateKey, nonce: try bytes(handshake.hostNonce))
        return (try RemoteHandshake.completeClient(state, welcome: welcome), host)
    }

    @Test func publicKeysAndFingerprintsMatch() throws {
        for vector in Self.vectors.keys {
            let identity = try vector.identity()
            #expect(identity.publicKey.value == vector.publicKey)
            #expect(identity.publicKey.fingerprint == vector.fingerprint)

            let parsed = try #require(RemotePublicKey(vector.publicKey))
            #expect(parsed.fingerprint == vector.fingerprint)
            #expect(parsed == identity.publicKey)
        }
    }

    @Test func importsTheDesktopsPkcs8Keys() throws {
        for vector in Self.vectors.keys {
            let der = try bytes(try #require(vector.pkcs8))
            let key = try P256.KeyAgreement.PrivateKey(derRepresentation: der)
            #expect(RemotePublicKey(key.publicKey).value == vector.publicKey)
        }
    }

    @Test func refusesWhatTheDesktopRefuses() {
        for text in Self.vectors.invalidPublicKeys {
            #expect(RemotePublicKey(text) == nil, "\(text)")
        }
    }

    @Test func helloMatches() throws {
        let (hello, _) = RemoteHandshake.createHello(
            identity: try handshake.clientStatic.identity(), host: try #require(RemotePublicKey(handshake.hostStatic.publicKey)),
            ephemeral: try handshake.clientEphemeral.identity().privateKey, nonce: try bytes(handshake.clientNonce))
        #expect(RemoteFrame.hello(hello) == (try RemoteWire.decodeFrame(handshake.hello)))
    }

    @Test func welcomeMatches() throws {
        guard case .hello(let hello) = try RemoteWire.decodeFrame(handshake.hello) else { Issue.record("not a hello"); return }
        let (welcome, _) = try RemoteHandshake.acceptHello(
            host: try handshake.hostStatic.identity(), client: try #require(RemotePublicKey(handshake.clientStatic.publicKey)),
            hello: hello, ephemeral: try handshake.hostEphemeral.identity().privateKey, nonce: try bytes(handshake.hostNonce))
        #expect(RemoteFrame.welcome(welcome) == (try RemoteWire.decodeFrame(handshake.welcome)))
    }

    @Test func agreementsTranscriptAndKeysMatch() throws {
        let (_, state) = RemoteHandshake.createHello(
            identity: try handshake.clientStatic.identity(), host: try #require(RemotePublicKey(handshake.hostStatic.publicKey)),
            ephemeral: try handshake.clientEphemeral.identity().privateKey, nonce: try bytes(handshake.clientNonce))
        guard case .welcome(let welcome) = try RemoteWire.decodeFrame(handshake.welcome) else { Issue.record("not a welcome"); return }
        let secrets = try RemoteHandshake.clientSecrets(state, welcome: welcome)
        #expect(Base64URL.encode(secrets.ee) == handshake.ee)
        #expect(Base64URL.encode(secrets.es) == handshake.es)
        #expect(Base64URL.encode(secrets.se) == handshake.se)
        #expect(Base64URL.encode(secrets.transcript) == handshake.transcript)
        #expect(Base64URL.encode(secrets.keys) == handshake.keys)
    }

    @Test func sealsTheSameFramesInBothDirections() throws {
        var (client, host) = try ciphers()
        for vector in handshake.clientToHost {
            #expect(try client.sealer.seal(Data(vector.message.utf8)) == frame(vector.frame))
        }
        for vector in handshake.hostToClient {
            #expect(try host.sealer.seal(Data(vector.message.utf8)) == frame(vector.frame))
        }
    }

    @Test func opensTheDesktopsFrames() throws {
        var (client, host) = try ciphers()
        for vector in handshake.hostToClient {
            let message = try client.opener.openMessage(frame(vector.frame))
            #expect(message == (try JSONDecoder().decode(RemoteSessionMessage.self, from: Data(vector.message.utf8))))
        }
        for vector in handshake.clientToHost {
            #expect(try host.opener.open(frame(vector.frame)) == Data(vector.message.utf8))
        }
    }

    @Test func refusesTamperedReplayedAndSkippedFrames() throws {
        let frames = try handshake.hostToClient.map { try frame($0.frame) }

        var tampered = frames[0]
        var data = Array(tampered.data)
        data[5] = data[5] == "A" ? "B" : "A"
        tampered.data = String(data)
        var (client, _) = try ciphers()
        #expect(throws: RemoteProtocolError.self) { try client.opener.open(tampered) }

        (client, _) = try ciphers()
        #expect(throws: RemoteProtocolError.self) { try client.opener.open(frames[1]) }

        (client, _) = try ciphers()
        _ = try client.opener.open(frames[0])
        #expect(throws: RemoteProtocolError.self) { try client.opener.open(frames[0]) }
        _ = try client.opener.open(frames[1])

        // A frame from another connection fails authentication: the transcript differs.
        let otherHost = RemoteIdentity.generate()
        let (hello, state) = RemoteHandshake.createHello(identity: try handshake.clientStatic.identity(), host: otherHost.publicKey)
        let (welcome, _) = try RemoteHandshake.acceptHello(
            host: otherHost, client: try #require(RemotePublicKey(handshake.clientStatic.publicKey)), hello: hello)
        var other = try RemoteHandshake.completeClient(state, welcome: welcome)
        #expect(throws: RemoteProtocolError.self) { try other.opener.open(frames[0]) }
    }

    @Test func nonceIsFourZeroBytesThenTheCounter() {
        let nonce = RemoteCipher.nonce(0x0102_0304_0506_0708)
        #expect(Array(nonce) == [0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func base64URLIsStrict() {
        #expect(Base64URL.encode(Data([0xfb, 0xff])) == "-_8")
        #expect(Base64URL.decode("-_8") == Data([0xfb, 0xff]))
        #expect(Base64URL.decode("+/8") == nil)
        #expect(Base64URL.decode("-_8=") == nil)
        #expect(Base64URL.decode("A") == nil)
    }
}
