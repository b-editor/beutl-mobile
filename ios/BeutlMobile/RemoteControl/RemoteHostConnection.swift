import Foundation

/// What a screen shows about the connection to a desktop.
enum RemoteConnectionState: Sendable, Equatable {
    case idle
    /// The relay socket is not open: the app is in the background, offline or not signed in.
    case waitingForRelay
    /// The relay is open but does not list the desktop as online.
    case hostOffline
    case connecting
    /// The desktop is asking its user to allow this phone. The connection tries again by itself.
    case awaitingApproval
    /// The desktop refused this phone (`untrusted`, `control-off`, `wrong-host`, `unsupported-version` or `invalid`).
    /// The connection has stopped; `start()` tries again.
    case rejected(RemoteRejectReason)
    case connected(RemoteSessionInfo)
    /// The last attempt failed or the transport dropped; the next attempt starts after the delay.
    case reconnecting(retryAfter: Duration, error: String)
    /// `stop()` was called.
    case stopped
}

/// The session a connection runs on.
struct RemoteSessionInfo: Sendable, Equatable {
    let sessionId: String
    /// True when an earlier session continued: nothing was lost.
    let resumed: Bool
    /// True when the desktop started a new session in place of an earlier one, for example after a restart: requests
    /// in flight have failed, and anything shown must be fetched again.
    let needsResync: Bool
    /// True while the session runs on a direct transport, such as the preview's DataChannel, not on the relay.
    let isDirect: Bool
    let protocolVersion: Int
    let capabilities: [String]
    let host: RemotePeerInfo?
}

/// The connection is not on a session yet, or has stopped.
struct RemoteNotConnectedError: Error, Equatable, Sendable {}

/// Keeps one desktop connected through the relay: waits for it to come online, runs the handshake, resumes the
/// session after drops, retries while the desktop asks for approval, and forwards the host's notifications across
/// sessions. This is the type the screens use.
///
/// While the preview streams, the session runs on the stream's DataChannel instead: ``move(to:)`` takes it there, and
/// it goes back to the relay when the channel ends.
///
/// ```swift
/// let connection = RemoteHostConnection(relay: relay, identity: identity, hostFingerprint: fingerprint, options: options)
/// await connection.start()
/// for await state in connection.states() { ... }
/// let result = try await connection.request("projects/list", params: .object([:]))
/// ```
actor RemoteHostConnection {
    nonisolated let hostFingerprint: String
    private let relay: RemoteRelayClient
    private let identity: RemoteIdentity
    private let options: RemoteClientOptions
    private let approvalRetry: Duration
    private let directTimeout: Duration
    private let backoff: [Duration]
    private let sleep: @Sendable (Duration) async throws -> Void

    /// What the loop waits for while it has a session.
    private enum Event: Sendable {
        /// The session's link with this number ended.
        case ended(RemoteSessionEnd, link: Int)
        /// ``offered`` has a direct transport to try.
        case offered
    }

    private var hostKey: RemotePublicKey?
    private var client: RemoteClient?
    private var runner: Task<Void, Never>?
    private var hadSession = false
    private let events = AsyncQueue<Event>()
    /// A direct transport the session has not tried yet.
    private var offered: (any RemoteTransport)?
    /// Counts the links the session was on, to tell the end of an earlier one from the current one's.
    private var links = 0
    private let stateBroadcast = Broadcast<RemoteConnectionState>(initial: .idle)
    private let notificationBroadcast = Broadcast<RemoteNotification>(replaysLatest: false)

    /// - Parameters:
    ///   - hostFingerprint: the desktop's key fingerprint, as the relay and the published devices list give it.
    ///   - hostKey: the desktop's key when it is already known (from `GET /api/v3/remote/devices`); otherwise it is
    ///     taken from the relay's peers list and checked against the fingerprint.
    ///   - directTimeout: how long a direct transport has for each round trip of the handshake. The session goes on over
    ///     the relay meanwhile, so it only limits how long a transport that leads nowhere is kept.
    init(
        relay: RemoteRelayClient, identity: RemoteIdentity, hostFingerprint: String, hostKey: RemotePublicKey? = nil,
        options: RemoteClientOptions, approvalRetry: Duration = .seconds(5), directTimeout: Duration = .seconds(10),
        backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)],
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.relay = relay
        self.identity = identity
        self.hostFingerprint = hostFingerprint
        self.hostKey = hostKey?.fingerprint == hostFingerprint ? hostKey : nil
        var options = options
        let notifications = notificationBroadcast
        options.session.notificationSink = { notifications.yield($0) }
        self.options = options
        self.approvalRetry = approvalRetry
        self.directTimeout = directTimeout
        self.backoff = backoff
        self.sleep = sleep
    }

    nonisolated var state: RemoteConnectionState { stateBroadcast.latest ?? .idle }

    /// The state now and every change after it.
    nonisolated func states() -> AsyncStream<RemoteConnectionState> { stateBroadcast.subscribe() }

    /// The host's notifications from the moment of subscribing, across reconnects and new sessions.
    nonisolated func notifications() -> AsyncStream<RemoteNotification> { notificationBroadcast.subscribe() }

    /// The current session, when there is one. Requests on it wait through a reconnect.
    var session: RemoteSession? {
        get async { await client?.session }
    }

    func start() {
        guard runner == nil else { return }
        runner = Task { await self.run() }
    }

    /// Ends the session on both sides and stops reconnecting.
    func stop() async {
        let current = runner
        runner = nil
        current?.cancel()
        await client?.close()
        await current?.value
        await dropOffered()
        stateBroadcast.yield(.stopped)
    }

    /// Moves the session to a direct transport, such as the preview's DataChannel, for a shorter way to the desktop and
    /// files the relay has no room for. Takes ownership of the transport.
    ///
    /// The session continues wherever it runs: it stays on the relay until the desktop answers on the transport, and goes
    /// back to the relay when the transport ends. Returns at once; ``states()`` tells when the session has moved.
    func move(to transport: any RemoteTransport) async {
        guard runner != nil else {
            await transport.close()
            return
        }
        let replaced = offered
        offered = transport
        events.push(.offered)
        await replaced?.close()
    }

    /// Waits until the session runs on a direct transport, at most `timeout`. Returns whether it does.
    nonisolated func waitForDirectTransport(timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await state in self.states() {
                    if case .connected(let info) = state, info.isDirect { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    /// Sends a request on the current session. Throws `RemoteNotConnectedError` before the first session.
    func request(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try await currentSession().request(method, params: params)
    }

    /// Sends a request with its own deadline, for operations such as a file transfer.
    func request(_ method: String, params: JSONValue? = nil, timeout: Duration) async throws -> JSONValue {
        try await currentSession().request(method, params: params, timeout: timeout)
    }

    func request<Params: Encodable & Sendable, Result: Decodable & Sendable>(
        _ method: String, params: Params, as type: Result.Type = Result.self
    ) async throws -> Result {
        try await currentSession().request(method, params: params, as: type)
    }

    func notify(_ method: String, params: JSONValue? = nil) async throws {
        try await currentSession().notify(method, params: params)
    }

    private func currentSession() async throws -> RemoteSession {
        guard let session = await client?.session, await !session.isClosed else { throw RemoteNotConnectedError() }
        return session
    }

    // MARK: Loop

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            guard let key = await waitForHost() else { break }
            let client = self.client ?? RemoteClient(identity: identity, host: key, options: options)
            self.client = client
            stateBroadcast.yield(.connecting)
            do {
                let transport = try await relay.open(peer: hostFingerprint)
                let connection = try await client.connect(over: transport)
                failures = 0
                switch await follow(connection, of: client) {
                case .disconnected:
                    continue
                case .closed(let reason):
                    if Task.isCancelled { break }
                    try await wait(&failures, error: reason ?? "The desktop ended the session.")
                }
            } catch let error as RemoteRejectedError {
                if error.reason != .approvalRequired {
                    stateBroadcast.yield(.rejected(error.reason))
                    runner = nil
                    await dropOffered()
                    return
                }
                stateBroadcast.yield(.awaitingApproval)
                do { try await sleep(approvalRetry) } catch { break }
            } catch {
                if Task.isCancelled { break }
                do { try await wait(&failures, error: String(describing: error)) } catch { break }
            }
        }
    }

    /// Publishes the session and returns once it has no link left, moving it to the direct transports offered meanwhile.
    private func follow(_ connection: RemoteConnection, of client: RemoteClient) async -> RemoteSessionEnd {
        var link = await publish(connection)
        // The session, once it is on a direct transport.
        var direct: RemoteSession?
        while let event = await events.next() {
            switch event {
            case .ended(let end, link: let number):
                // The end of a link the session has moved off says nothing about the one it is on.
                if number == link { return end }
            case .offered:
                guard let transport = offered else { continue }
                // One direct transport follows another only over the relay. Both can be the same channel, whose path was
                // lost and came back: until the session has left the channel, the desktop takes a hello on it for a
                // frame of the earlier link, and nothing answers.
                if let direct {
                    events.push(.offered)
                    return await direct.waitForEnd()
                }
                offered = nil
                // When this fails before the desktop answered, the session is where it was. When it fails later, the
                // session has left its link, and that link's end is among the events.
                if let moved = try? await client.connect(over: transport, timeout: directTimeout) {
                    link = await publish(moved)
                    direct = moved.session
                }
            }
        }
        return .disconnected
    }

    /// Says that the session is connected, and returns the number under which its link's end will arrive.
    private func publish(_ connection: RemoteConnection) async -> Int {
        let session = connection.session
        stateBroadcast.yield(.connected(RemoteSessionInfo(
            sessionId: session.id, resumed: connection.resumed, needsResync: !connection.resumed && hadSession,
            isDirect: await session.isDirect, protocolVersion: await session.protocolVersion,
            capabilities: await session.capabilities, host: await session.hostInfo)))
        hadSession = true
        links += 1
        let link = links
        let events = events
        Task { events.push(.ended(await session.waitForEnd(), link: link)) }
        return link
    }

    private func dropOffered() async {
        let transport = offered
        offered = nil
        await transport?.close()
    }

    private func wait(_ failures: inout Int, error: String) async throws {
        let delay = backoff[min(failures, backoff.count - 1)]
        failures += 1
        stateBroadcast.yield(.reconnecting(retryAfter: delay, error: error))
        try await sleep(delay)
    }

    /// Waits until the relay lists the desktop. Returns nil when cancelled.
    private func waitForHost() async -> RemotePublicKey? {
        for await peers in relay.peerUpdates() {
            if Task.isCancelled { return nil }
            if let peer = peers.first(where: { $0.fingerprint == hostFingerprint && $0.role == "host" }),
               let key = hostKey ?? RemotePublicKey(peer.key), key.fingerprint == hostFingerprint {
                hostKey = key
                return key
            }
            let next: RemoteConnectionState = relay.status == .connected ? .hostOffline : .waitingForRelay
            if state != next { stateBroadcast.yield(next) }
        }
        return nil
    }
}
