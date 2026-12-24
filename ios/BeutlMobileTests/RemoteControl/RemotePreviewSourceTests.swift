import Foundation
import Testing
@testable import BeutlMobile

/// The preview's methods on the wire, over the fake relay and desktop.
@Suite(.timeLimit(.minutes(4)))
struct RemotePreviewSourceTests {
    let relay = FakeRelay()
    let host = FakeHost()
    let identity = RemoteIdentity.generate()
    let sleeps = SleepRecorder()

    private func connect(capabilities: [String] = ["projects", "playback"]) async throws
        -> (RemoteRelayClient, RemoteHostConnection)
    {
        await host.set(capabilities: capabilities)
        let configuration = RemoteRelayConfiguration.bearer(
            baseURL: URL(string: "https://beutl.test")!, deviceName: "iPhone", appVersion: "0.1.0", accessToken: { "t" })
        let relayClient = RemoteRelayClient(
            key: identity.publicKey, configuration: configuration, socketFactory: relay.factory, sleep: sleeps.sleep)
        await relayClient.setActive(true)
        var options = RemoteClientOptions(
            info: RemotePeerInfo(name: "Beutl for iOS", version: "0.1.0"), capabilities: ["projects", "playback", "timeline"])
        options.handshakeTimeout = .seconds(300)
        let connection = RemoteHostConnection(
            relay: relayClient, identity: identity, hostFingerprint: await host.publicKey.fingerprint,
            options: options, sleep: sleeps.sleep)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        await connection.start()
        try await eventually("connected") {
            if case .connected = connection.state { return true }
            return false
        }
        return (relayClient, connection)
    }

    @Test func sendsTheOfferAndCandidatesAndReadsTheDesktopsSignals() async throws {
        let (relayClient, connection) = try await connect()
        let source = RemotePreviewSource(connection: connection)
        let events = await source.events(projectId: "p")
        var iterator = events.makeAsyncIterator()

        let offer = RemotePreviewOfferParams(
            projectId: "p", connectionId: "c1", sdp: "v=0", iceServers: PreviewIceServers.standard)
        async let offered: Void = source.offer(offer)
        let request = try await next(host.received)
        #expect(request["method"] == .string(RemotePlaybackMethods.offer))
        #expect(try JSONValue.decode(RemotePreviewOfferParams.self, from: request["params"] ?? .null) == offer)
        await host.respond(to: request, result: .null)
        try await offered

        async let candidate: Void = source.candidate(
            RemotePreviewCandidateParams(projectId: "p", connectionId: "c1", candidate: "candidate:1", sdpMid: "0"))
        let candidateRequest = try await next(host.received)
        #expect(candidateRequest["method"] == .string(RemotePlaybackMethods.candidate))
        #expect(candidateRequest["params"]?["candidate"] == .string("candidate:1"))
        await host.respond(to: candidateRequest, result: .null)
        try await candidate

        // Another project's signal is skipped; this one's arrives as the desktop sent it.
        let other = RemotePreviewSignal(projectId: "q", type: .answer, connectionId: "c9", sdp: "x")
        let answer = RemotePreviewSignal(projectId: "p", type: .answer, connectionId: "c1", sdp: "v=0 answer", hdr: false)
        await host.notifyClient(RemotePlaybackMethods.signal, params: try JSONValue.encode(other))
        await host.notifyClient(RemotePlaybackMethods.signal, params: try JSONValue.encode(answer))
        #expect(await iterator.next() == .signal(answer))

        let state = StubPreviewSource.sample(isPlaying: true, position: 1.5)
        await host.notifyClient(RemotePlaybackMethods.changed, params: try JSONValue.encode(state))
        #expect(await iterator.next() == .changed(state))

        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func playbackMethodsReturnTheDesktopsState() async throws {
        let (relayClient, connection) = try await connect()
        let source = RemotePreviewSource(connection: connection)
        let state = StubPreviewSource.sample(isPlaying: false, position: 2)

        async let stepped = source.step(projectId: "p", frames: -1)
        let request = try await next(host.received)
        #expect(request["method"] == .string(RemotePlaybackMethods.step))
        #expect(request["params"]?["frames"] == .integer(-1))
        await host.respond(to: request, result: try JSONValue.encode(state))
        #expect(try await stepped == state)

        async let closed: Void = source.close(projectId: "p")
        let close = try await next(host.received)
        #expect(close["method"] == .string(RemotePlaybackMethods.close))
        #expect(close["params"]?["projectId"] == .string("p"))
        await host.respond(to: close, result: .null)
        await closed

        await connection.stop()
        await relayClient.setActive(false)
    }

    /// A quality lost with its session would leave the stream at another one than the phone asked for.
    @Test func asksForTheQualityAgainOnANewSession() async throws {
        let (relayClient, connection) = try await connect()
        let source = RemotePreviewSource(connection: connection, retryDelay: .milliseconds(10))
        async let asked: Void = source.setQuality(projectId: "p", mode: .background)
        #expect(try await next(host.received)["method"] == .string(RemotePlaybackMethods.setQuality))

        // The desktop restarts before it answers.
        await host.set(forgetsSessions: true)
        await host.drop()
        let again = try await next(host.received)
        #expect(again["method"] == .string(RemotePlaybackMethods.setQuality))
        #expect(again["params"]?["mode"] == .string("background"))
        await host.respond(to: again, result: .null)
        try await asked

        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func subscribesToTheTimelineAndReadsItsChanges() async throws {
        let (relayClient, connection) = try await connect(capabilities: ["projects", "playback", "timeline"])
        let source = RemotePreviewSource(connection: connection)
        let events = await source.events(projectId: "p")
        var iterator = events.makeAsyncIterator()
        let overview = StubPreviewSource.overview(scene: "Scenes/Intro.scene")

        async let subscribed = source.subscribeTimeline(projectId: "p", scene: "Scenes/Intro.scene")
        let request = try await next(host.received)
        #expect(request["method"] == .string(RemoteTimelineMethods.subscribe))
        #expect(try JSONValue.decode(RemoteTimelineParams.self, from: request["params"] ?? .null)
            == RemoteTimelineParams(projectId: "p", scene: "Scenes/Intro.scene"))
        await host.respond(to: request, result: try JSONValue.encode(overview))
        #expect(try await subscribed == overview)

        // Another project's overview is skipped.
        var other = overview
        other.projectId = "q"
        var changed = overview
        changed.tracks.removeLast()
        await host.notifyClient(RemoteTimelineMethods.changed, params: try JSONValue.encode(other))
        await host.notifyClient(RemoteTimelineMethods.changed, params: try JSONValue.encode(changed))
        #expect(await iterator.next() == .timeline(changed))

        async let unsubscribed: Void = source.unsubscribeTimeline(projectId: "p")
        let unsubscribe = try await next(host.received)
        #expect(unsubscribe["method"] == .string(RemoteTimelineMethods.unsubscribe))
        #expect(unsubscribe["params"]?["projectId"] == .string("p"))
        await host.respond(to: unsubscribe, result: .null)
        await unsubscribed

        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func saysWhenTheDesktopHasNoTimeline() async throws {
        let (relayClient, connection) = try await connect()
        let source = RemotePreviewSource(connection: connection)
        await #expect(throws: RemoteTimelineUnsupportedError.self) {
            _ = try await source.subscribeTimeline(projectId: "p", scene: nil)
        }
        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func saysToUpdateADesktopWithoutPlayback() async throws {
        let (relayClient, connection) = try await connect(capabilities: ["projects"])
        let source = RemotePreviewSource(connection: connection)
        await #expect(throws: RemotePlaybackUnsupportedError.self) {
            _ = try await source.state(projectId: "p", scene: nil)
        }
        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func usesItsTurnProviderAndFallsBackToStunWithoutOne() async throws {
        let (relayClient, connection) = try await connect()
        let servers = [
            RemoteIceServer(urls: ["turn:relay.example:3478"], username: "temporary", credential: "secret")
        ]
        let source = RemotePreviewSource(connection: connection, turnServers: { servers })
        #expect(try await source.turnIceServers() == servers)

        let fallback = RemotePreviewSource(connection: connection)
        #expect(try await fallback.turnIceServers() == PreviewIceServers.standard)
        await connection.stop()
        await relayClient.setActive(false)
    }
}
