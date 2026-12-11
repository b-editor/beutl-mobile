import Foundation

struct RemoteClientOptions: Sendable {
    /// Who this client is, sent in `initialize`.
    var info: RemotePeerInfo
    /// The features this client supports. The session gets the ones the host supports too.
    var capabilities: [String] = []
    var handshakeTimeout: Duration = .seconds(30)
    var session = RemoteSessionOptions()
    var protocolVersion = RemoteProtocolConstants.protocolVersion
    var minProtocolVersion = RemoteProtocolConstants.minimumProtocolVersion

    init(info: RemotePeerInfo, capabilities: [String] = []) {
        self.info = info
        self.capabilities = capabilities
    }
}

/// The outcome of `RemoteClient.connect(over:)`.
struct RemoteConnection: Sendable {
    let session: RemoteSession
    /// False when the session is new and initialized: anything shown from an earlier session must be fetched again.
    let resumed: Bool
}

/// The phone's side of the channel to one desktop. Each `connect(over:)` runs the key exchange on a new transport
/// and resumes the current session on it, so the same call reconnects after a drop and moves the session from the
/// relay to a DataChannel.
///
/// Mirrors `RemoteClient` in b-editor/beutl `src/Beutl.RemoteControl/RemoteClient.cs`.
actor RemoteClient {
    nonisolated let identity: RemoteIdentity
    nonisolated let host: RemotePublicKey
    private let options: RemoteClientOptions
    private var connecting = false

    private(set) var session: RemoteSession?

    init(identity: RemoteIdentity, host: RemotePublicKey, options: RemoteClientOptions) {
        self.identity = identity
        self.host = host
        self.options = options
    }

    /// Takes ownership of the transport. Throws `RemoteRejectedError` when the host refuses this device.
    func connect(over transport: any RemoteTransport) async throws -> RemoteConnection {
        guard !connecting else {
            await transport.close()
            throw RemoteProtocolError("A connection attempt is already running.")
        }
        connecting = true
        defer { connecting = false }

        var previous: RemoteSession?
        if let current = session, await !current.isClosed { previous = current }
        // Stop reading the old link first, so the position sent in open cannot move while the host answers.
        if let previous { await previous.detach() }

        var position: RemoteResume?
        if let previous { position = RemoteResume(session: previous.id, received: await previous.received) }
        let resume = position
        let (link, opened) = try await Self.withTimeout(options.handshakeTimeout, onTimeout: { await transport.close() }) {
            try await self.handshake(over: transport, resume: resume)
        }

        if opened.resumed {
            guard let previous, opened.session == previous.id else {
                await link.dispose()
                throw RemoteProtocolError("The host resumed a session this client did not ask for.")
            }
            try await previous.attach(link, peerReceived: opened.received)
            return RemoteConnection(session: previous, resumed: true)
        }

        // The host no longer has the session, for example after a restart. Fail what was in flight and start over.
        if let previous { await previous.closeCore(reason: "The host started a new session.", notifyPeer: false) }
        let session = RemoteSession(id: opened.session, peer: host, options: options.session)
        do {
            try await session.attach(link, peerReceived: opened.received)
        } catch {
            await session.closeCore(reason: "The host sent a bad opened.", notifyPeer: false)
            throw error
        }
        self.session = session
        let params = RemoteInitializeParams(
            protocolVersion: options.protocolVersion, minProtocolVersion: options.minProtocolVersion,
            capabilities: options.capabilities, client: options.info)
        do {
            try await Self.withTimeout(options.handshakeTimeout, onTimeout: {}) {
                try await session.initializeClient(params)
            }
        } catch {
            await session.close(reason: "initialize failed")
            throw error
        }
        return RemoteConnection(session: session, resumed: false)
    }

    /// Ends the current session on both sides.
    func close(reason: String? = "The client stopped.") async {
        await session?.close(reason: reason)
    }

    private nonisolated func handshake(
        over transport: any RemoteTransport, resume: RemoteResume?
    ) async throws -> (RemoteLink, RemoteOpenedMessage) {
        var link: RemoteLink?
        do {
            let (hello, state) = RemoteHandshake.createHello(identity: identity, host: host)
            try await transport.send(RemoteWire.encodeText(RemoteFrame.hello(hello)))
            guard let text = try await transport.receive() else {
                throw RemoteProtocolError("The transport closed during the handshake.")
            }
            let cipher: RemoteCipher
            switch try RemoteWire.decodeFrame(text) {
            case .welcome(let welcome): cipher = try RemoteHandshake.completeClient(state, welcome: welcome)
            case .reject(let reject): throw RemoteRejectedError(reason: reject.reason)
            default: throw RemoteProtocolError("Expected a welcome or a reject.")
            }
            let opened = RemoteLink(transport: transport, cipher: cipher)
            link = opened
            opened.post(.open(RemoteOpenMessage(resume: resume)))
            guard case .opened(let message) = try await opened.receive() else {
                throw RemoteProtocolError("Expected opened.")
            }
            return (opened, message)
        } catch {
            if let link { await link.dispose() } else { await transport.close() }
            throw error
        }
    }

    /// Runs `operation`, giving up after `timeout`. `onTimeout` unblocks an operation that does not observe
    /// cancellation, such as one waiting on a transport.
    static func withTimeout<T: Sendable>(
        _ timeout: Duration, onTimeout: @escaping @Sendable () async -> Void,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                await onTimeout()
                throw RemoteProtocolError("The handshake timed out.")
            }
            return value
        }
    }
}
