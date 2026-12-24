import Foundation
import Synchronization
@testable import BeutlMobile

/// Routes envelopes between in-memory sockets the way Beutl Web's relay does (beutl-web
/// `packages/api/src/remote/relay.ts`): presence lists, frames by fingerprint, close and unreachable.
actor FakeRelay {
    private struct Device {
        let id: Int
        let socket: FakeRelaySocket
        let peer: RemoteRelayPeer
    }

    private var devices: [Device] = []
    private var nextId = 0
    private(set) var connections = 0
    private(set) var requests: [URLRequest] = []
    var refuses = false

    func set(refuses: Bool) { self.refuses = refuses }

    /// The socket factory a `RemoteRelayClient` uses.
    nonisolated var factory: RemoteRelaySocketFactory {
        { request in try await self.connect(request) }
    }

    func connect(_ request: URLRequest) throws -> any RemoteRelaySocket {
        requests.append(request)
        guard !refuses else { throw URLError(.badServerResponse) }
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
        guard let key = RemotePublicKey(item("key")) else { throw URLError(.badURL) }
        nextId += 1
        let peer = RemoteRelayPeer(
            role: item("role"), key: key.value, fingerprint: key.fingerprint, name: item("name"),
            platform: item("platform"), version: item("version"))
        let socket = FakeRelaySocket(relay: self, id: nextId)
        // A device that connects again replaces its earlier socket.
        for old in devices where old.peer.fingerprint == peer.fingerprint { old.socket.deliverClose() }
        devices.removeAll { $0.peer.fingerprint == peer.fingerprint }
        devices.append(Device(id: nextId, socket: socket, peer: peer))
        connections += 1
        announce()
        return socket
    }

    /// Drops every socket, as when Beutl Web restarts.
    func dropAll() {
        let all = devices
        devices = []
        for device in all { device.socket.deliverClose() }
    }

    var online: [String] { devices.map(\.peer.name) }

    fileprivate func receive(from id: Int, _ text: String) {
        guard let sender = devices.first(where: { $0.id == id }),
              let envelope = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = envelope["type"] as? String, let to = envelope["to"] as? String,
              let connection = envelope["connection"] as? String
        else { return }
        guard let target = devices.first(where: { $0.peer.fingerprint == to }) else {
            if type == "frame" { sender.socket.deliver(["type": "unreachable", "to": to, "connection": connection]) }
            return
        }
        switch type {
        case "frame":
            target.socket.deliver(["type": "frame", "from": sender.peer.fingerprint, "connection": connection, "frame": envelope["frame"] ?? ""])
        case "close":
            target.socket.deliver(["type": "close", "from": sender.peer.fingerprint, "connection": connection])
        default:
            break
        }
    }

    fileprivate func disconnect(_ id: Int) {
        guard devices.contains(where: { $0.id == id }) else { return }
        devices.removeAll { $0.id == id }
        announce()
    }

    private func announce() {
        for device in devices {
            let others = devices.filter { $0.id != device.id }.map { peer -> [String: String] in
                ["role": peer.peer.role, "key": peer.peer.key, "fingerprint": peer.peer.fingerprint,
                 "name": peer.peer.name, "platform": peer.peer.platform, "version": peer.peer.version]
            }
            device.socket.deliver(["type": "peers", "peers": others])
        }
    }
}

/// The device's end of a socket to `FakeRelay`.
final class FakeRelaySocket: RemoteRelaySocket {
    private let relay: FakeRelay
    private let id: Int
    private let incoming = AsyncQueue<String>()

    fileprivate init(relay: FakeRelay, id: Int) {
        self.relay = relay
        self.id = id
    }

    func send(_ text: String) async throws {
        guard !incoming.isFinished else { throw URLError(.networkConnectionLost) }
        await relay.receive(from: id, text)
    }

    func receive() async throws -> String? {
        await incoming.next()
    }

    func close() async {
        incoming.finish()
        await relay.disconnect(id)
    }

    fileprivate func deliver(_ envelope: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: envelope)
        incoming.push(String(decoding: data, as: UTF8.self))
    }

    fileprivate func deliverClose() {
        incoming.finish()
    }
}

/// A desktop on the fake relay: it opens a host socket and hands every new connection to a `FakeHost`, the way the
/// desktop's `RemoteRelayClient` raises `TransportOpened`.
actor FakeDesktop {
    let host: FakeHost
    /// Hands new connections to the host; off for tests that exchange raw frames.
    let serves: Bool
    private let socket: any RemoteRelaySocket
    private var transports: [String: DesktopTransport] = [:]
    private(set) var frames: [(from: String, connection: String, frame: String)] = []
    /// Connections the phone closed.
    private(set) var closes: [String] = []

    private init(host: FakeHost, serves: Bool, socket: any RemoteRelaySocket) {
        self.host = host
        self.serves = serves
        self.socket = socket
    }

    static func connect(
        to relay: FakeRelay, host: FakeHost, name: String = "Studio Mac", serves: Bool = true
    ) async throws -> FakeDesktop {
        var components = URLComponents(string: "https://relay.test/api/v3/remote/relay")!
        components.queryItems = [
            URLQueryItem(name: "role", value: "host"), URLQueryItem(name: "key", value: await host.publicKey.value),
            URLQueryItem(name: "name", value: name), URLQueryItem(name: "platform", value: "macOS"),
            URLQueryItem(name: "version", value: "2.0.0"),
        ]
        let socket = try await relay.connect(URLRequest(url: components.url!))
        let desktop = FakeDesktop(host: host, serves: serves, socket: socket)
        Task { await desktop.run() }
        return desktop
    }

    func sendEnvelope(_ envelope: [String: String]) async throws {
        try await socket.send(String(decoding: JSONSerialization.data(withJSONObject: envelope), as: UTF8.self))
    }

    func leave() async {
        await socket.close()
    }

    private func run() async {
        while let text = try? await socket.receive() {
            guard let envelope = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let type = envelope["type"] as? String
            else { continue }
            let from = envelope["from"] as? String ?? ""
            let connection = envelope["connection"] as? String ?? ""
            let key = "\(from)/\(connection)"
            switch type {
            case "frame":
                let frame = envelope["frame"] as? String ?? ""
                frames.append((from, connection, frame))
                if let transport = transports[key] {
                    transport.incoming.push(frame)
                } else {
                    let transport = DesktopTransport(desktop: self, peer: from, connection: connection)
                    transports[key] = transport
                    transport.incoming.push(frame)
                    if serves {
                        let host = host
                        Task { await host.serve(transport) }
                    }
                }
            case "close":
                closes.append(connection)
                transports.removeValue(forKey: key)?.incoming.finish()
            default:
                break
            }
        }
        for transport in transports.values { transport.incoming.finish() }
    }

    fileprivate func forget(_ transport: DesktopTransport) async {
        guard transports.removeValue(forKey: "\(transport.peer)/\(transport.connection)") != nil else { return }
        try? await sendEnvelope(["type": "close", "to": transport.peer, "connection": transport.connection])
    }

    final class DesktopTransport: RemoteTransport {
        let peer: String
        let connection: String
        let incoming = AsyncQueue<String>()
        private let desktop: FakeDesktop

        init(desktop: FakeDesktop, peer: String, connection: String) {
            self.desktop = desktop
            self.peer = peer
            self.connection = connection
        }

        func send(_ frame: String) async throws {
            guard !incoming.isFinished else { throw RemoteTransportClosedError() }
            try await desktop.sendEnvelope(["type": "frame", "to": peer, "connection": connection, "frame": frame])
        }

        func receive() async throws -> String? {
            await incoming.next()
        }

        func close() async {
            incoming.finish()
            await desktop.forget(self)
        }
    }
}

/// The desktop's end of the preview's control channel, whose transports a ``FakeHost`` serves. As on the desktop, a frame
/// goes to the transport the host has on the channel, whatever the frame is, and opens another once that one has closed.
final class FakeHostChannel: Sendable {
    private struct State {
        var transport: Transport?
        var missing: Int
    }

    private let host: FakeHost
    private let state: Mutex<State>
    private let sendFrame: @Sendable (String) -> Void

    /// - Parameters:
    ///   - missing: how many of the first frames get lost with an earlier link that the desktop is still closing.
    ///   - send: puts a frame on the channel to the phone.
    init(host: FakeHost, missing: Int = 0, send: @escaping @Sendable (String) -> Void) {
        self.host = host
        state = Mutex(State(missing: missing))
        sendFrame = send
    }

    /// The phone sent a frame.
    func received(_ frame: String) {
        let opened = state.withLock { state -> Transport? in
            if state.missing > 0 {
                state.missing -= 1
                return nil
            }
            if let transport = state.transport, transport.incoming.push(frame) { return nil }
            let transport = Transport(sendFrame: sendFrame)
            transport.incoming.push(frame)
            state.transport = transport
            return transport
        }
        if let opened { Task { [host] in await host.serve(opened) } }
    }

    /// The channel closed.
    func closed() {
        state.withLock { $0.transport }?.incoming.finish()
    }

    private final class Transport: RemoteTransport {
        let isDirect = true
        let incoming = AsyncQueue<String>()
        private let sendFrame: @Sendable (String) -> Void

        init(sendFrame: @escaping @Sendable (String) -> Void) {
            self.sendFrame = sendFrame
        }

        func send(_ frame: String) async throws {
            guard !incoming.isFinished else { throw RemoteTransportClosedError() }
            sendFrame(frame)
        }

        func receive() async throws -> String? {
            await incoming.next()
        }

        func close() async {
            incoming.finish()
        }
    }
}

/// A phone connected to a ``FakeHost`` over a ``FakeRelay``, for tests of what runs on the connection.
struct FakePhone: Sendable {
    let host: FakeHost
    let relay: RemoteRelayClient
    let connection: RemoteHostConnection

    static func connect(capabilities: [String]) async throws -> FakePhone {
        let relay = FakeRelay(), host = FakeHost(), identity = RemoteIdentity.generate()
        await host.set(capabilities: capabilities)
        let relayClient = RemoteRelayClient(
            key: identity.publicKey,
            configuration: .bearer(
                baseURL: URL(string: "https://beutl.test")!, deviceName: "iPhone", appVersion: "0.1.0",
                accessToken: { "t" }),
            socketFactory: relay.factory)
        await relayClient.setActive(true)
        var options = RemoteClientOptions(
            info: RemotePeerInfo(name: "Beutl for iOS", version: "0.1.0"), capabilities: capabilities)
        options.handshakeTimeout = .seconds(300)
        let connection = RemoteHostConnection(
            relay: relayClient, identity: identity, hostFingerprint: await host.publicKey.fingerprint, options: options,
            directTimeout: .seconds(300))
        _ = try await FakeDesktop.connect(to: relay, host: host)
        await connection.start()
        let phone = FakePhone(host: host, relay: relayClient, connection: connection)
        try await eventually("connected") { phone.session != nil }
        return phone
    }

    /// The session the connection is on now, if it is on one.
    var session: RemoteSessionInfo? {
        if case .connected(let info) = connection.state { info } else { nil }
    }

    func stop() async {
        await connection.stop()
        await relay.setActive(false)
    }
}
