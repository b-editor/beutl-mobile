import Foundation
import Synchronization
import Testing
@testable import BeutlMobile

/// The adapters between the screens and the remote control client, on an in-process relay and desktop.
@MainActor
struct RemoteControlClientTests {
    let relay = FakeRelay()
    let identity = RemoteIdentity.generate()

    private func makeClient(deadlines: DeadlineController? = nil) -> RemoteControlClient {
        var configuration = RemoteRelayConfiguration.bearer(
            baseURL: URL(string: "https://beutl.test")!, deviceName: "Yuto's iPhone", appVersion: "0.1.0",
            accessToken: { "token" })
        configuration.backoff = [.milliseconds(10)]
        let relayClient = RemoteRelayClient(
            key: identity.publicKey, configuration: configuration, socketFactory: relay.factory,
            sleep: { try await Task.sleep(for: $0) })
        var options = RemoteClientOptions(info: RemotePeerInfo(name: "Beutl for iOS", version: "0.1.0"))
        options.handshakeTimeout = .seconds(300)
        options.session.requestTimeout = .seconds(300)
        if let deadlines { options.session.deadlineSleep = deadlines.sleep }
        return RemoteControlClient(
            identity: identity, relay: relayClient, options: options,
            approvalRetry: .milliseconds(20), backoff: [.milliseconds(10)])
    }

    private func makeHost(capabilities: [String] = ["projects"]) async -> FakeHost {
        let host = FakeHost()
        await host.set(capabilities: capabilities)
        return host
    }

    private func stop(_ client: RemoteControlClient) async {
        client.connect(toHost: nil)
        client.setActive(false)
        await client.relay.setActive(false)
    }

    /// Picks a desktop once the relay lists it. Before, the phone takes the desktop for offline and fails what it is asked
    /// for at once, so a test that asks right after the pick would depend on how fast the relay connected.
    private func connect(_ client: RemoteControlClient, to fingerprint: String) async throws {
        try await eventually("the desktop online") {
            await MainActor.run { client.onlinePeers.contains { $0.fingerprint == fingerprint } }
        }
        client.connect(toHost: fingerprint)
    }

    // MARK: Status

    @Test func listsTheOnlineDesktopsAndThisPhonesFingerprint() async throws {
        let client = makeClient()
        #expect(client.deviceFingerprint == identity.publicKey.fingerprint)
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host, name: "Studio Mac")
        try await eventually("the desktop online") { await MainActor.run { !client.onlinePeers.isEmpty } }
        let peer = try #require(client.onlinePeers.first)
        #expect(peer.role == .host)
        #expect(peer.name == "Studio Mac")
        #expect(peer.fingerprint == (await host.publicKey.fingerprint))
        await stop(client)
        try await eventually("no desktop online") { await MainActor.run { client.onlinePeers.isEmpty } }
    }

    @Test func showsApprovalUntilTheDesktopAllowsThePhone() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        await host.set(reject: .approvalRequired)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        client.connect(toHost: fingerprint)
        try await eventually("approval pending") {
            await MainActor.run { client.controlState(forHost: fingerprint) == .approvalPending }
        }
        await host.set(reject: nil)
        try await eventually("connected") { await MainActor.run { client.controlState(forHost: fingerprint) == .connected } }
        #expect(client.controlState(forHost: "another") == .idle)
        await stop(client)
    }

    @Test func showsUntrustedAndAsksAgainWhenPickedAgain() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        await host.set(reject: .untrusted)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        client.connect(toHost: fingerprint)
        try await eventually("untrusted") { await MainActor.run { client.controlState(forHost: fingerprint) == .untrusted } }
        await host.set(reject: nil)
        client.connect(toHost: fingerprint)
        try await eventually("connected") { await MainActor.run { client.controlState(forHost: fingerprint) == .connected } }
        await stop(client)
    }

    @Test func showsControlOffAndAsksAgainWhenPickedAgain() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        await host.set(reject: .controlOff)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        client.connect(toHost: fingerprint)
        try await eventually("control off") {
            await MainActor.run { client.controlState(forHost: fingerprint) == .controlOff }
        }
        await host.set(reject: nil)
        client.connect(toHost: fingerprint)
        try await eventually("connected") { await MainActor.run { client.controlState(forHost: fingerprint) == .connected } }
        await stop(client)
    }

    @Test func switchingDesktopsDropsTheFirstConnection() async throws {
        let client = makeClient()
        client.setActive(true)
        let first = await makeHost(), second = await makeHost()
        let firstDesktop = try await FakeDesktop.connect(to: relay, host: first, name: "Studio Mac")
        _ = try await FakeDesktop.connect(to: relay, host: second, name: "ThinkPad")
        let a = await first.publicKey.fingerprint, b = await second.publicKey.fingerprint
        client.connect(toHost: a)
        try await eventually("first connected") { await MainActor.run { client.controlState(forHost: a) == .connected } }
        client.connect(toHost: b)
        #expect(client.controlState(forHost: a) == .idle)
        try await eventually("second connected") { await MainActor.run { client.controlState(forHost: b) == .connected } }
        // The phone closed its relay connection to the first desktop.
        try await eventually("the first connection closed") { await !firstDesktop.closes.isEmpty }
        await stop(client)
    }

    @Test func mapsEveryConnectionState() {
        #expect(RemoteControlClient.controlState(.hostOffline) == .idle)
        #expect(RemoteControlClient.controlState(.waitingForRelay) == .idle)
        #expect(RemoteControlClient.controlState(.reconnecting(retryAfter: .seconds(1), error: "x")) == .connecting)
        #expect(RemoteControlClient.controlState(.awaitingApproval) == .approvalPending)
        #expect(RemoteControlClient.controlState(.rejected(.controlOff)) == .controlOff)
        #expect(RemoteControlClient.controlState(.rejected(.wrongHost)) == .untrusted)
    }

    // MARK: Projects

    nonisolated private static func project(_ id: String, version: String? = "v1") -> RemoteProject {
        RemoteProject(
            id: id, name: id.capitalized, path: "/p/\(id).bep", isMissing: false, threadCount: 0, unreadThreadCount: 0,
            agentState: .idle, isOpen: false, thumbnailVersion: version)
    }

    nonisolated private static func list(_ ids: [String]) -> JSONValue {
        try! JSONValue.encode(RemoteProjectList(projects: ids.map { project($0) }))
    }

    /// Answers the phone's requests as the desktop does, recording them.
    private final class Responder: Sendable {
        let requests = AsyncQueue<JSONValue>()
        let task: Task<Void, Never>

        init(host: FakeHost, answer: @escaping @Sendable (String, JSONValue?) -> JSONValue) {
            let requests = requests
            task = Task {
                while let request = await host.received.next() {
                    guard case .string(let method)? = request["method"], request["id"] != nil else { continue }
                    requests.push(request)
                    await host.respond(to: request, result: answer(method, request["params"]))
                }
            }
        }

        deinit { task.cancel() }
    }

    @Test func listsProjectsAndThumbnailsOverTheConnection() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let responder = Responder(host: host) { method, _ in
            switch method {
            case "projects/list": Self.list(["a", "b"])
            case "projects/thumbnail": try! JSONValue.encode(RemoteThumbnail(version: "v1", width: 0, height: 0))
            default: .null
            }
        }
        // The source exists before the pick, as the screen asks for it first.
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        #expect(try await source.listProjects().map(\.id) == ["a", "b"])

        let thumbnail = try await source.thumbnail(id: "a", maxSize: 240, version: "v1")
        #expect(thumbnail == RemoteThumbnail(version: "v1", width: 0, height: 0))
        _ = try await next(responder.requests)
        let request = try await next(responder.requests)
        #expect(request["method"] == "projects/thumbnail")
        #expect(request["params"] == .object(["id": "a", "maxSize": .integer(240), "version": "v1"]))
        await stop(client)
    }

    @Test func waitsForApprovalBeforeListing() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        await host.set(reject: .approvalRequired)
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let responder = Responder(host: host) { _, _ in Self.list(["a"]) }
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        let listing = Task { try await source.listProjects() }
        try await eventually("approval pending") {
            await MainActor.run { client.controlState(forHost: fingerprint) == .approvalPending }
        }
        await host.set(reject: nil)
        #expect(try await listing.value.map(\.id) == ["a"])
        _ = responder
        await stop(client)
    }

    @Test func forwardsProjectsChanged() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let responder = Responder(host: host) { _, _ in Self.list(["a"]) }
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        let changes = AsyncQueue<RemoteProjectsChanged>()
        let stream = await source.changes()
        let reader = Task { for await change in stream { changes.push(change) } }
        _ = try await source.listProjects()

        let change = RemoteProjectsChanged(changed: [Self.project("b")], removed: [], order: ["b", "a"])
        await host.notifyClient("projects/changed", params: try JSONValue.encode(change))
        #expect(try await next(changes) == change)
        reader.cancel()
        _ = responder
        await stop(client)
    }

    @Test func listsAgainWhenTheDesktopStartsANewSession() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let lists = LockedCounter()
        let responder = Responder(host: host) { method, _ in
            guard method == "projects/list" else { return .null }
            return lists.increment() == 1 ? Self.list(["a", "b"]) : Self.list(["c", "a"])
        }
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        let changes = AsyncQueue<RemoteProjectsChanged>()
        let stream = await source.changes()
        let reader = Task { for await change in stream { changes.push(change) } }
        #expect(try await source.listProjects().map(\.id) == ["a", "b"])

        // The desktop restarts: the phone reconnects and gets a new session (`resumed: false`).
        await host.set(forgetsSessions: true)
        await host.drop()
        let change = try await next(changes)
        #expect(change.changed.map(\.id) == ["c", "a"])
        #expect(change.removed == ["b"])
        #expect(change.order == ["c", "a"])
        reader.cancel()
        _ = responder
        await stop(client)
    }

    @Test func aSilentDesktopTimesOutTheProjectListSoItCanBeRetried() async throws {
        let deadlines = DeadlineController()
        let client = makeClient(deadlines: deadlines)
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)

        let first = Task { try await source.listProjects() }
        let request = try await next(host.received)
        #expect(request["method"] == "projects/list")
        deadlines.fireNext()
        await #expect(throws: RemoteRequestTimeoutError(method: "projects/list")) { try await first.value }
        let cancel = try await next(host.received)
        #expect(cancel["method"] == "$/cancelRequest")

        // The desktop answers the retry: the screen can list again.
        let retry = Task { try await source.listProjects() }
        let retryRequest = try await next(host.received)
        await host.respond(to: retryRequest, result: Self.list(["a"]))
        #expect(try await retry.value.map(\.id) == ["a"])
        await stop(client)
    }

    @Test func saysWhenTheDesktopCannotListProjects() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost(capabilities: ["threads"])
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        await #expect(throws: RemoteProjectsUnsupportedError.self) { try await source.listProjects() }
        await stop(client)
    }

    @Test func asksADesktopThatHasItForTheReducedPreviewQuality() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost(capabilities: ["playback", "playback.reduced"])
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.previewSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)

        async let changed: Void = source.setQuality(projectId: "p", mode: .reduced)
        let request = try await next(host.received)
        #expect(request["method"] == "preview/setQuality")
        #expect(request["params"] == .object(["projectId": "p", "mode": "reduced"]))
        await host.respond(to: request, result: .null)
        try await changed
        await stop(client)
    }

    @Test func aSilentDesktopDoesNotHoldADetachedProjectClose() async throws {
        let deadlines = DeadlineController()
        let client = makeClient(deadlines: deadlines)
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.agentSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        try await eventually("connected") {
            await MainActor.run { client.controlState(forHost: fingerprint) == .connected }
        }

        let closing = Task { await source.closeProject(id: "p") }
        let request = try await next(host.received)
        #expect(request["method"] == "projects/close")
        deadlines.fireNext()
        await closing.value
        let cancel = try await next(host.received)
        #expect(cancel["method"] == "$/cancelRequest")
        await stop(client)
    }

    @Test func aTimedOutThreadSubscriptionSubscribesAgain() async throws {
        let deadlines = DeadlineController()
        let client = makeClient(deadlines: deadlines)
        client.setActive(true)
        let host = await makeHost(capabilities: ["projects", "threads"])
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.agentSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        try await eventually("connected") {
            await MainActor.run { client.controlState(forHost: fingerprint) == .connected }
        }

        let updates = await source.subscribe(projectId: "p", threadId: "th")
        var iterator = updates.makeAsyncIterator()
        let firstRequest = try await next(host.received)
        #expect(firstRequest["method"] == "threads/subscribe")
        deadlines.fireNext()
        let cancel = try await next(host.received)
        #expect(cancel["method"] == "$/cancelRequest")

        // After the timeout the source subscribes again, so live updates still recover.
        let retryRequest = try await next(host.received)
        #expect(retryRequest["method"] == "threads/subscribe")
        let subscribed = RemoteThreadSubscribed(isRunning: false, turnId: nil)
        await host.respond(to: retryRequest, result: try JSONValue.encode(subscribed))
        #expect(await iterator.next() == .subscribed(subscribed))
        await stop(client)
    }

    @Test func tellsWhenTheDesktopWentBackInOrderWithTheEvents() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost(capabilities: ["projects", "threads", "threads.rewind"])
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let connection = try #require(client.agentSource(forHost: fingerprint) as? RemoteAgentSource).connection
        try await connect(client, to: fingerprint)
        // With an offline copy of its own, which holds two turns.
        let root = FileManager.default.temporaryDirectory.appending(path: "BeutlCacheTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCacheStore(root: root)
        let source = RemoteAgentSource(connection: connection, cache: cache)
        let turns = (1...3).map { index in
            FakeTurn(threadId: "th", turnId: "t\(index)", at: .now).user("q\(index)").events
                .map { RemoteTimelineEntry(event: $0) }
        }
        await cache.saveHistory(
            RemoteThreadHistory(events: turns[0] + turns[1], start: 0, hasMore: false), before: nil,
            host: fingerprint, projectId: "p", threadId: "th")

        let updates = await source.subscribe(projectId: "p", threadId: "th")
        var iterator = updates.makeAsyncIterator()
        let request = try await next(host.received)
        let subscribed = RemoteThreadSubscribed(isRunning: false, turnId: nil)
        await host.respond(to: request, result: try JSONValue.encode(subscribed))
        #expect(await iterator.next() == .subscribed(subscribed))
        // The desktop tells only phones that list the capability.
        #expect(await connection.session?.supports("threads.rewind") == true)

        let rewound = RemoteThreadRewound(threadId: "th", rewoundTurnId: "t2", throughTurnId: "t1")
        let batch = RemoteThreadEvents(threadId: "th", events: turns[2])
        // Another thread's is skipped.
        let other = RemoteThreadRewound(threadId: "other", rewoundTurnId: "t9")
        await host.notifyClient("threads/rewound", params: try JSONValue.encode(other))
        await host.notifyClient("threads/rewound", params: try JSONValue.encode(rewound))
        await host.notifyClient("threads/event", params: try JSONValue.encode(batch))
        #expect(await iterator.next() == .rewound(rewound))
        #expect(await iterator.next() == .events(batch))
        #expect(await cache.loadHistory(before: nil, host: fingerprint, projectId: "p", threadId: "th")?.events
            == turns[0] + turns[2])
        await stop(client)
    }

    @Test func aProjectListResyncTriesAgainAfterATimeout() async throws {
        let deadlines = DeadlineController()
        let client = makeClient(deadlines: deadlines)
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.projectSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        let changes = AsyncQueue<RemoteProjectsChanged>()
        let stream = await source.changes()
        let reader = Task { for await change in stream { changes.push(change) } }

        let listing = Task { try await source.listProjects() }
        let initial = try await next(host.received)
        await host.respond(to: initial, result: Self.list(["a"]))
        #expect(try await listing.value.map(\.id) == ["a"])

        // A new session asks for a resync; its first answer is too late and the source asks again.
        await host.set(forgetsSessions: true)
        await host.drop()
        let resync = try await next(host.received)
        #expect(resync["method"] == "projects/list")
        deadlines.fireNext()
        let cancel = try await next(host.received)
        #expect(cancel["method"] == "$/cancelRequest")
        let retried = try await next(host.received)
        #expect(retried["method"] == "projects/list")
        await host.respond(to: retried, result: Self.list(["b"]))

        let change = try await next(changes)
        #expect(change.changed.map(\.id) == ["b"])
        #expect(change.removed == ["a"])
        reader.cancel()
        await stop(client)
    }

    // MARK: Acting on threads

    @Test func sendsThreadActionsOverTheConnection() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost(capabilities: ["projects", "threads", "threads.write"])
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let responder = Responder(host: host) { method, _ in
            switch method {
            case "agents/providers": try! JSONValue.encode(FakeAgentSource.sampleProviders)
            case "threads/create": try! JSONValue.encode(RemoteThreadCreated(threadId: "th2"))
            case "threads/send": try! JSONValue.encode(RemoteThreadSent(isQueued: true))
            default: .null
            }
        }
        let source = client.agentSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)

        #expect(try await source.providers().defaultProviderId == "claude")
        #expect(try await source.createThread(
            projectId: "p", providerId: "codex", model: "gpt-6.2", reasoningEffort: nil) == "th2")
        #expect(try await source.send(projectId: "p", threadId: "th2", text: "Hi", frame: nil).isQueued == true)
        try await source.respondPermission(projectId: "p", threadId: "th2", requestId: "r1", decision: .rejectAlways)
        try await source.answerQuestion(projectId: "p", threadId: "th2", requestId: "r2", answers: ["q1": ["A", "B"]])
        try await source.cancelTurn(projectId: "p", threadId: "th2")

        var sent: [String: JSONValue] = [:]
        for _ in 0..<6 {
            let request = try await next(responder.requests)
            guard case .string(let method)? = request["method"] else { continue }
            sent[method] = request["params"] ?? .null
        }
        #expect(sent["threads/create"] == .object([
            "projectId": "p", "providerId": "codex", "model": "gpt-6.2",
        ]))
        #expect(sent["threads/send"] == .object(["projectId": "p", "threadId": "th2", "text": "Hi"]))
        #expect(sent["threads/respondPermission"] == .object([
            "projectId": "p", "threadId": "th2", "requestId": "r1", "decision": "rejectAlways",
        ]))
        #expect(sent["threads/answerQuestion"] == .object([
            "projectId": "p", "threadId": "th2", "requestId": "r2", "answers": .object(["q1": .array(["A", "B"])]),
        ]))
        #expect(sent["threads/cancelTurn"] == .object(["projectId": "p", "threadId": "th2"]))
        _ = responder
        await stop(client)
    }

    @Test func saysWhenTheDesktopTakesNoActionsFromPhones() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost(capabilities: ["projects", "threads"])
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let source = client.agentSource(forHost: fingerprint)
        try await connect(client, to: fingerprint)
        await #expect(throws: RemoteThreadActionsUnsupportedError.self) {
            _ = try await source.send(projectId: "p", threadId: "th", text: "Hi", frame: nil)
        }
        await stop(client)
    }

    @Test func theModelShowsTheDesktopsProjects() async throws {
        let client = makeClient()
        client.setActive(true)
        let host = await makeHost()
        _ = try await FakeDesktop.connect(to: relay, host: host)
        let fingerprint = await host.publicKey.fingerprint
        let responder = Responder(host: host) { _, _ in Self.list(["a", "b"]) }
        try await connect(client, to: fingerprint)
        let model = ProjectListModel(source: client.projectSource(forHost: fingerprint))
        let run = Task { await model.run() }
        try await eventually("loaded") { await MainActor.run { model.loadState == .loaded } }
        #expect(model.order == ["a", "b"])

        let change = RemoteProjectsChanged(changed: [], removed: ["a"], order: ["b"])
        await host.notifyClient("projects/changed", params: try JSONValue.encode(change))
        try await eventually("the change applied") { await MainActor.run { model.order == ["b"] } }
        run.cancel()
        _ = responder
        await stop(client)
    }
}

/// Counts calls from any thread.
final class LockedCounter: Sendable {
    private let value = Mutex(0)

    func increment() -> Int {
        value.withLock { value in
            value += 1
            return value
        }
    }
}
