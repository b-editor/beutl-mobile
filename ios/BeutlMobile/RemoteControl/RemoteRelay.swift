import Foundation
import Synchronization

/// A device of the same account that the relay lists as online.
struct RemoteRelayPeer: Codable, Hashable, Sendable {
    var role: String
    var key: String
    var fingerprint: String
    var name: String
    var platform: String
    var version: String
}

/// One WebSocket to the relay, as text messages.
protocol RemoteRelaySocket: Sendable {
    func send(_ text: String) async throws
    /// Returns nil once the socket has closed.
    func receive() async throws -> String?
    func close() async
}

/// Opens the relay socket for a request that already carries the query and the sign-in headers.
typealias RemoteRelaySocketFactory = @Sendable (URLRequest) async throws -> any RemoteRelaySocket

struct RemoteRelayConfiguration: Sendable {
    /// The Beutl Web API origin, such as `https://beutl.beditor.net`.
    var baseURL: URL
    /// How this device appears in the relay's peers list and on the desktop.
    var deviceName: String
    var platform = "iOS"
    var appVersion: String
    /// Adds the account's credentials to the relay request: `Authorization`, and `DPoP` for native sign-in.
    var authorize: @Sendable (URLRequest) async throws -> URLRequest
    /// Delays before each reconnect after a failure; the last one repeats.
    var backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)]

    init(
        baseURL: URL, deviceName: String, appVersion: String,
        authorize: @escaping @Sendable (URLRequest) async throws -> URLRequest
    ) {
        self.baseURL = baseURL
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.authorize = authorize
    }

    /// A configuration that sends `Authorization: Bearer <token>` with the token the closure returns.
    static func bearer(
        baseURL: URL, deviceName: String, appVersion: String,
        accessToken: @escaping @Sendable () async throws -> String
    ) -> RemoteRelayConfiguration {
        RemoteRelayConfiguration(baseURL: baseURL, deviceName: deviceName, appVersion: appVersion) { request in
            var request = request
            request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            return request
        }
    }

    /// `GET /api/v3/remote/relay` with this device's role, key and labels, each at most 100 characters.
    func relayRequest(key: RemotePublicKey) -> URLRequest {
        var components = URLComponents(url: baseURL.appending(path: "api/v3/remote/relay"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "role", value: "client"),
            URLQueryItem(name: "key", value: key.value),
            URLQueryItem(name: "name", value: String(deviceName.prefix(100))),
            URLQueryItem(name: "platform", value: String(platform.prefix(100))),
            URLQueryItem(name: "version", value: String(appVersion.prefix(100))),
        ]
        return URLRequest(url: components.url!)
    }
}

/// Where the relay socket is.
enum RemoteRelayStatus: Sendable, Equatable {
    /// Not started, or stopped while the app is in the background.
    case inactive
    case connecting
    case connected
    /// The socket ended or could not open; the next attempt starts after the delay.
    case waiting(retryAfter: Duration, error: String)
}

/// This device's socket to the Beutl Web relay. The relay forwards frames between the devices of one account and
/// lists which of them are online (b-editor/beutl `docs/remote-control/README.md`, "Beutl Web relay"). Each
/// (peer, connection ID) pair is one transport.
///
/// Call `setActive(true)` while the app is in the foreground and `setActive(false)` when it leaves; the relay
/// reconnects with back-off only while active.
///
/// Mirrors `RemoteRelayClient` in b-editor/beutl `src/Beutl.RemoteControl/RemoteRelayClient.cs`.
actor RemoteRelayClient {
    nonisolated let key: RemotePublicKey
    private let configuration: RemoteRelayConfiguration
    private let socketFactory: RemoteRelaySocketFactory
    private let sleep: @Sendable (Duration) async throws -> Void

    private var active = false
    private var runner: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var socket: (any RemoteRelaySocket)?
    private var outgoing: AsyncStream<String>.Continuation?
    private var transports: [TransportKey: RemoteRelayTransport] = [:]

    private let statusBroadcast = Broadcast<RemoteRelayStatus>(initial: .inactive)
    private let peersBroadcast = Broadcast<[RemoteRelayPeer]>(initial: [])

    private struct TransportKey: Hashable {
        let peer: String
        let connection: String
    }

    init(
        key: RemotePublicKey, configuration: RemoteRelayConfiguration,
        socketFactory: @escaping RemoteRelaySocketFactory = URLSessionRelaySocket.connect,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.key = key
        self.configuration = configuration
        self.socketFactory = socketFactory
        self.sleep = sleep
    }

    nonisolated var status: RemoteRelayStatus { statusBroadcast.latest ?? .inactive }

    /// The other online devices of the account, as the relay last listed them.
    nonisolated var peers: [RemoteRelayPeer] { peersBroadcast.latest ?? [] }

    /// The status now and every change after it.
    nonisolated func statusUpdates() -> AsyncStream<RemoteRelayStatus> { statusBroadcast.subscribe() }

    /// The peers now and every change after it.
    nonisolated func peerUpdates() -> AsyncStream<[RemoteRelayPeer]> { peersBroadcast.subscribe() }

    /// Starts or stops the socket. While inactive no socket is open and every relay transport has ended.
    func setActive(_ isActive: Bool) async {
        guard isActive != active else { return }
        active = isActive
        if isActive {
            let previous = stopping
            runner = Task {
                // A loop that is still winding down must finish first, so only one socket is ever open.
                await previous?.value
                await self.run()
            }
        } else {
            let current = runner
            runner = nil
            stopping = current
            current?.cancel()
            await socket?.close()
            await current?.value
        }
    }

    /// Starts a connection to a peer, as a phone does: a new connection ID for each attempt.
    func open(peer fingerprint: String) throws -> RemoteRelayTransport {
        guard socket != nil, outgoing != nil else { throw RemoteTransportClosedError() }
        let transport = RemoteRelayTransport(relay: self, peer: fingerprint, connection: Self.newConnectionId())
        transports[TransportKey(peer: fingerprint, connection: transport.connection)] = transport
        return transport
    }

    // MARK: Socket loop

    private func run() async {
        var failures = 0
        while active, !Task.isCancelled {
            statusBroadcast.yield(.connecting)
            var errorText = "The relay closed the connection."
            do {
                let request = try await configuration.authorize(configuration.relayRequest(key: key))
                let socket = try await socketFactory(request)
                guard active, !Task.isCancelled else {
                    await socket.close()
                    break
                }
                if await serve(socket) { failures = 0 }
            } catch {
                errorText = String(describing: error)
            }
            guard active, !Task.isCancelled else { break }
            let delay = configuration.backoff[min(failures, configuration.backoff.count - 1)]
            failures += 1
            statusBroadcast.yield(.waiting(retryAfter: delay, error: errorText))
            do {
                try await sleep(delay)
            } catch {
                break
            }
        }
        if !active { statusBroadcast.yield(.inactive) }
    }

    /// Runs one socket until it ends. Returns true when the relay accepted it (sent its peers list).
    private func serve(_ socket: any RemoteRelaySocket) async -> Bool {
        let (stream, continuation) = AsyncStream<String>.makeStream()
        self.socket = socket
        outgoing = continuation
        let writer = Task {
            do {
                for await text in stream { try await socket.send(text) }
            } catch {
                // A failed send ends the socket, which ends the receive loop.
                await socket.close()
            }
        }
        var accepted = false
        do {
            while let text = try await socket.receive() {
                if handle(text) { accepted = true }
            }
        } catch {
            // The relay went away or sent something this client cannot read. Either way, this socket is done.
        }
        continuation.finish()
        writer.cancel()
        await socket.close()
        self.socket = nil
        outgoing = nil
        let ended = transports.values
        transports = [:]
        for transport in ended { transport.complete() }
        peersBroadcast.yield([])
        return accepted
    }

    /// Returns true for a peers list.
    private func handle(_ text: String) -> Bool {
        guard let envelope = try? JSONDecoder().decode(IncomingEnvelope.self, from: Data(text.utf8)) else { return false }
        switch envelope.type {
        case "peers":
            // Connected first, so a subscriber that sees the peers also sees the relay as connected.
            if statusBroadcast.latest != .connected { statusBroadcast.yield(.connected) }
            onPeers(envelope.peers ?? [])
            return true
        case "frame":
            guard let from = envelope.from, let connection = envelope.connection, let frame = envelope.frame else { break }
            // A phone only opens connections; a frame on one it does not know has nowhere to go.
            transports[TransportKey(peer: from, connection: connection)]?.deliver(frame)
        case "close":
            if let from = envelope.from, let connection = envelope.connection { end(peer: from, connection: connection) }
        case "unreachable":
            if let to = envelope.to, let connection = envelope.connection { end(peer: to, connection: connection) }
        default:
            break
        }
        return false
    }

    private func onPeers(_ peers: [RemoteRelayPeer]) {
        let online = Set(peers.map(\.fingerprint))
        let gone = transports.filter { !online.contains($0.key.peer) }
        for (key, transport) in gone {
            transports.removeValue(forKey: key)
            // A peer that left cannot answer on its connections any more.
            transport.complete()
        }
        peersBroadcast.yield(peers)
    }

    private func end(peer: String, connection: String) {
        transports.removeValue(forKey: TransportKey(peer: peer, connection: connection))?.complete()
    }

    // MARK: Transport support

    fileprivate func post(_ envelope: OutgoingEnvelope) throws {
        let text = try RemoteWire.encodeText(envelope)
        guard text.utf8.count <= RemoteProtocolConstants.maxRelayMessageBytes else {
            throw RemoteMessageTooLargeError(size: text.utf8.count)
        }
        guard let outgoing, case .enqueued = outgoing.yield(text) else { throw RemoteTransportClosedError() }
    }

    fileprivate func forget(_ transport: RemoteRelayTransport) {
        let key = TransportKey(peer: transport.peer, connection: transport.connection)
        guard transports[key] === transport else { return }
        transports.removeValue(forKey: key)
        try? post(OutgoingEnvelope(type: "close", to: transport.peer, connection: transport.connection, frame: nil))
    }

    /// 1 to 64 characters of `A-Za-z0-9_-`: 16 random bytes in base64url.
    static func newConnectionId() -> String {
        Base64URL.encode(RemoteHandshake.randomNonce().prefix(16))
    }

    fileprivate struct OutgoingEnvelope: Encodable {
        let type: String
        let to: String
        let connection: String
        let frame: String?
    }

    private struct IncomingEnvelope: Decodable {
        let type: String?
        let from: String?
        let to: String?
        let connection: String?
        let frame: String?
        let peers: [RemoteRelayPeer]?
    }
}

/// One connection to one peer through the relay.
final class RemoteRelayTransport: RemoteTransport {
    let peer: String
    let connection: String
    private let relay: RemoteRelayClient
    private let incoming = AsyncQueue<String>()
    private let closed = Mutex(false)

    fileprivate init(relay: RemoteRelayClient, peer: String, connection: String) {
        self.relay = relay
        self.peer = peer
        self.connection = connection
    }

    func send(_ frame: String) async throws {
        guard !closed.withLock({ $0 }) else { throw RemoteTransportClosedError() }
        try await relay.post(.init(type: "frame", to: peer, connection: connection, frame: frame))
    }

    func receive() async throws -> String? {
        await incoming.next()
    }

    func close() async {
        guard !closed.withLock({ closed in defer { closed = true }; return closed }) else { return }
        incoming.finish()
        await relay.forget(self)
    }

    fileprivate func deliver(_ frame: String) {
        incoming.push(frame)
    }

    /// The peer, the relay or the socket ended the connection.
    fileprivate func complete() {
        closed.withLock { $0 = true }
        incoming.finish()
    }
}

/// The relay socket on `URLSessionWebSocketTask`.
final class URLSessionRelaySocket: RemoteRelaySocket {
    private let task: URLSessionWebSocketTask

    private init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    static func connect(_ request: URLRequest) async throws -> any RemoteRelaySocket {
        var request = request
        if let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = components.scheme == "http" ? "ws" : components.scheme == "https" ? "wss" : components.scheme
            request.url = components.url
        }
        let task = URLSession.shared.webSocketTask(with: request)
        // The relay sends at most 512 KiB; allow some slack, as the desktop does.
        task.maximumMessageSize = 2 * RemoteProtocolConstants.maxRelayMessageBytes
        task.resume()
        return URLSessionRelaySocket(task: task)
    }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String? {
        // URLSession reports a closed socket, a refused upgrade and a network failure alike, by throwing.
        while true {
            switch try await task.receive() {
            case .string(let text): return text
            case .data: continue
            @unknown default: continue
            }
        }
    }

    func close() async {
        task.cancel(with: .normalClosure, reason: nil)
    }
}
