import Foundation
import Synchronization
import Testing
@testable import BeutlMobile

/// Records back-off delays and returns at once, so reconnect tests do not wait.
final class SleepRecorder: Sendable {
    private let delays = Mutex<[Duration]>([])

    var recorded: [Duration] { delays.withLock { $0 } }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] delay in
            delays.withLock { $0.append(delay) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

struct RemoteRelayTests {
    let relay = FakeRelay()
    let host = FakeHost()
    let identity = RemoteIdentity.generate()
    let sleeps = SleepRecorder()

    private func makeClient(token: String = "token-1") -> RemoteRelayClient {
        var configuration = RemoteRelayConfiguration.bearer(
            baseURL: URL(string: "https://beutl.test")!, deviceName: "Yuto's iPhone", appVersion: "0.1.0",
            accessToken: { token })
        configuration.backoff = [.seconds(1), .seconds(2)]
        return RemoteRelayClient(key: identity.publicKey, configuration: configuration, socketFactory: relay.factory, sleep: sleeps.sleep)
    }

    private func waitForPeer(_ client: RemoteRelayClient, _ fingerprint: String) async throws {
        try await eventually("the peer") { client.peers.contains { $0.fingerprint == fingerprint } }
    }

    @Test func connectsWithTheDeviceQueryAndToken() async throws {
        let client = makeClient()
        await client.setActive(true)
        try await eventually("connected") { client.status == .connected }
        let request = try #require(await relay.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        let url = try #require(request.url)
        #expect(url.path == "/api/v3/remote/relay")
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        #expect(query == ["role": "client", "key": identity.publicKey.value, "name": "Yuto's iPhone", "platform": "iOS", "version": "0.1.0"])
        await client.setActive(false)
        #expect(client.status == .inactive)
    }

    @Test func listsPeersAndRoutesFramesBothWays() async throws {
        let client = makeClient()
        await client.setActive(true)
        let desktop = try await FakeDesktop.connect(to: relay, host: host, serves: false)
        let hostFingerprint = await host.publicKey.fingerprint
        try await waitForPeer(client, hostFingerprint)
        let peer = try #require(client.peers.first)
        #expect(peer.role == "host")
        #expect(peer.name == "Studio Mac")
        #expect(peer.key == (await host.publicKey.value))

        let transport = try await client.open(peer: hostFingerprint)
        try await transport.send("ping")
        try await eventually("the frame") { await desktop.frames.count == 1 }
        let frame = try #require(await desktop.frames.first)
        #expect(frame.from == identity.publicKey.fingerprint)
        #expect(frame.connection == transport.connection)
        #expect(frame.frame == "ping")

        try await desktop.sendEnvelope(["type": "frame", "to": identity.publicKey.fingerprint, "connection": transport.connection, "frame": "pong"])
        #expect(try await transport.receive() == "pong")
        await client.setActive(false)
    }

    @Test func closeFromThePeerEndsTheTransport() async throws {
        let client = makeClient()
        await client.setActive(true)
        let desktop = try await FakeDesktop.connect(to: relay, host: host, serves: false)
        let hostFingerprint = await host.publicKey.fingerprint
        try await waitForPeer(client, hostFingerprint)
        let transport = try await client.open(peer: hostFingerprint)
        try await desktop.sendEnvelope(["type": "close", "to": identity.publicKey.fingerprint, "connection": transport.connection])
        #expect(try await transport.receive() == nil)
        await #expect(throws: RemoteTransportClosedError.self) { try await transport.send("late") }
        await client.setActive(false)
    }

    @Test func closingATransportTellsThePeer() async throws {
        let client = makeClient()
        await client.setActive(true)
        let desktop = try await FakeDesktop.connect(to: relay, host: host, serves: false)
        let hostFingerprint = await host.publicKey.fingerprint
        try await waitForPeer(client, hostFingerprint)
        let transport = try await client.open(peer: hostFingerprint)
        try await transport.send("hello")
        try await eventually("the frame") { await desktop.frames.count == 1 }
        await transport.close()
        #expect(try await transport.receive() == nil)
        try await eventually("the close") { await desktop.closes == [transport.connection] }
        await client.setActive(false)
    }

    @Test func unreachablePeersEndTheTransport() async throws {
        let client = makeClient()
        await client.setActive(true)
        try await eventually("connected") { client.status == .connected }
        let transport = try await client.open(peer: "nobody")
        try await transport.send("hello")
        #expect(try await transport.receive() == nil)
        await client.setActive(false)
    }

    @Test func aPeerLeavingEndsItsTransports() async throws {
        let client = makeClient()
        await client.setActive(true)
        let desktop = try await FakeDesktop.connect(to: relay, host: host, serves: false)
        let hostFingerprint = await host.publicKey.fingerprint
        try await waitForPeer(client, hostFingerprint)
        let transport = try await client.open(peer: hostFingerprint)
        await desktop.leave()
        #expect(try await transport.receive() == nil)
        try await eventually("the peer to leave") { client.peers.isEmpty }
        await client.setActive(false)
    }

    @Test func refusesFramesOverTheRelayLimit() async throws {
        let client = makeClient()
        await client.setActive(true)
        try await eventually("connected") { client.status == .connected }
        let transport = try await client.open(peer: "nobody")
        await #expect(throws: RemoteMessageTooLargeError.self) {
            try await transport.send(String(repeating: "x", count: RemoteProtocolConstants.maxRelayMessageBytes))
        }
        await client.setActive(false)
    }

    @Test func reconnectsWithBackoffWhileActive() async throws {
        let client = makeClient()
        await client.setActive(true)
        try await eventually("connected") { client.status == .connected }
        let transport = try await client.open(peer: "nobody")

        await relay.set(refuses: true)
        await relay.dropAll()
        // The socket's transports end with it.
        #expect(try await transport.receive() == nil)
        try await eventually("two failed attempts") { sleeps.recorded.count >= 3 }
        #expect(Array(sleeps.recorded.prefix(3)) == [.seconds(1), .seconds(2), .seconds(2)])

        await relay.set(refuses: false)
        try await eventually("reconnected") { client.status == .connected }

        // Inactive: the socket closes and no attempt follows.
        await client.setActive(false)
        let attempts = await relay.requests.count
        try await Task.sleep(for: .milliseconds(50))
        #expect(await relay.requests.count == attempts)
        #expect(await relay.online.isEmpty)
        await #expect(throws: RemoteTransportClosedError.self) { try await client.open(peer: "nobody") }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct RemoteHostConnectionTests {
    let relay = FakeRelay()
    let host = FakeHost()
    let identity = RemoteIdentity.generate()
    let sleeps = SleepRecorder()

    private func makeRelay() -> RemoteRelayClient {
        let configuration = RemoteRelayConfiguration.bearer(
            baseURL: URL(string: "https://beutl.test")!, deviceName: "iPhone", appVersion: "0.1.0", accessToken: { "t" })
        return RemoteRelayClient(key: identity.publicKey, configuration: configuration, socketFactory: relay.factory, sleep: sleeps.sleep)
    }

    private func makeConnection(_ relayClient: RemoteRelayClient) async -> RemoteHostConnection {
        var options = RemoteClientOptions(info: RemotePeerInfo(name: "Beutl for iOS", version: "0.1.0"), capabilities: ["threads"])
        // No test here is about the handshake timeout, which is wall-clock time: long enough that a stalled runner
        // cannot reach it, so a stuck handshake fails on the suite's time limit instead.
        options.handshakeTimeout = .seconds(300)
        return RemoteHostConnection(
            relay: relayClient, identity: identity, hostFingerprint: await host.publicKey.fingerprint, options: options,
            approvalRetry: .milliseconds(10), sleep: sleeps.sleep)
    }

    private func isConnected(_ state: RemoteConnectionState) -> Bool {
        if case .connected = state { return true }
        return false
    }

    @Test func connectsWhenTheDesktopComesOnlineAndResumesAfterADrop() async throws {
        let relayClient = makeRelay()
        await relayClient.setActive(true)
        let connection = await makeConnection(relayClient)
        await connection.start()
        try await eventually("host offline") { connection.state == .hostOffline }

        _ = try await FakeDesktop.connect(to: relay, host: host)
        try await eventually("connected") { isConnected(connection.state) }
        guard case .connected(let info) = connection.state else { return }
        #expect(!info.resumed)
        #expect(!info.needsResync)
        #expect(info.capabilities == ["threads"])

        let notifications = connection.notifications()
        async let result = connection.request("projects/list")
        let request = try await next(host.received)
        await host.respond(to: request, result: .array(["p1"]))
        #expect(try await result == .array(["p1"]))

        // The transport drops; the session resumes on a new relay connection.
        let handshakes = await host.handshakes
        await host.drop()
        try await eventually("a new handshake") { await host.handshakes > handshakes }
        try await eventually("resumed") {
            if case .connected(let info) = connection.state { return info.resumed }
            return false
        }
        await host.notifyClient("thread/updated")
        var iterator = notifications.makeAsyncIterator()
        #expect(await iterator.next()?.method == "thread/updated")

        // The desktop restarts: a new session, and the app must resync.
        await host.set(forgetsSessions: true)
        await host.drop()
        try await eventually("a new session") {
            if case .connected(let info) = connection.state { return info.needsResync }
            return false
        }

        await connection.stop()
        #expect(connection.state == .stopped)
        await relayClient.setActive(false)
    }

    @Test func waitsWhileTheDesktopAsksForApproval() async throws {
        let relayClient = makeRelay()
        await relayClient.setActive(true)
        await host.set(reject: .approvalRequired)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let connection = await makeConnection(relayClient)
        await connection.start()
        try await eventually("awaiting approval") { connection.state == .awaitingApproval }

        await host.set(reject: nil)
        try await eventually("connected") { isConnected(connection.state) }
        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func stopsWhenTheDesktopRefuses() async throws {
        let relayClient = makeRelay()
        await relayClient.setActive(true)
        await host.set(reject: .untrusted)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let connection = await makeConnection(relayClient)
        await connection.start()
        try await eventually("rejected") { connection.state == .rejected(.untrusted) }
        await #expect(throws: RemoteNotConnectedError.self) { try await connection.request("projects/list") }
        await relayClient.setActive(false)
    }

    @Test func restartingAfterControlOffStillReportsResync() async throws {
        let relayClient = makeRelay()
        await relayClient.setActive(true)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let connection = await makeConnection(relayClient)
        await connection.start()
        try await eventually("connected") { isConnected(connection.state) }
        guard case .connected(let first) = connection.state else { return }
        #expect(!first.needsResync)

        await host.set(reject: .controlOff)
        await host.drop()
        try await eventually("control off") { connection.state == .rejected(.controlOff) }

        await host.set(forgetsSessions: true)
        await host.set(reject: nil)
        await connection.start()
        try await eventually("new session") {
            if case .connected(let info) = connection.state { return info.needsResync }
            return false
        }

        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func agentRequestsEndWhenTheDesktopRefuses() async throws {
        let relayClient = makeRelay()
        await relayClient.setActive(true)
        await host.set(reject: .untrusted)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let connection = await makeConnection(relayClient)
        await connection.start()
        try await eventually("rejected") { connection.state == .rejected(.untrusted) }

        let source = RemoteAgentSource(connection: connection)
        let error = await withTaskGroup(of: (any Error)?.self) { group in
            group.addTask {
                do {
                    _ = try await source.openProject(id: "p")
                    return nil
                } catch {
                    return error
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return TimedOut(description: "The open still waits.")
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        #expect(error as? RemoteRejectedError == RemoteRejectedError(reason: .untrusted))
        await relayClient.setActive(false)
    }

    @Test func waitsForTheRelay() async throws {
        let relayClient = makeRelay()
        let connection = await makeConnection(relayClient)
        await connection.start()
        try await eventually("waiting for the relay") { connection.state == .waitingForRelay }
        await connection.stop()
    }
}
