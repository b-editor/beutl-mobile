import Foundation
import Testing
@testable import BeutlMobile

private let projectOne = RemoteProject(
    id: "p", name: "Project", path: "/p.bep", isMissing: false, threadCount: 1, unreadThreadCount: 0,
    agentState: .idle, isOpen: true, lastEditedAt: "2026-12-17T09:00:00Z",
    scene: RemoteSceneSummary(width: 1920, height: 1080, frameRate: "30/1", duration: 12), thumbnailVersion: "v1")

private let threadOne = RemoteThreadSummary(
    id: "th", title: "First thread", provider: "claude", isPinned: false, isArchived: false, isUnread: false,
    state: .idle, updatedAt: "2026-12-17T09:00:00Z")

private let openedOne = RemoteProjectOpened(
    project: projectOne, joined: true,
    scenes: [RemoteSceneInfo(
        path: "Main.scene", name: "Main", width: 1920, height: 1080, frameRate: "30/1", duration: 12)],
    threads: [threadOne], previewScene: "Main.scene", moreThreads: false)

private func entries(_ turn: FakeTurn) -> [RemoteTimelineEntry] {
    turn.events.map { RemoteTimelineEntry(event: $0) }
}

private func temporaryCacheRoot() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "BeutlCacheTests-\(UUID().uuidString)")
}

struct RemoteCacheStoreTests {
    @Test func keepsProjectListsOpenedProjectsAndConversationPagesPerHost() async throws {
        let root = temporaryCacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteCacheStore(root: root)

        await store.saveProjects([projectOne], host: "host")
        await store.saveOpened(openedOne, host: "host", projectId: "p")
        let thumbnail = RemoteThumbnail(version: "v1", width: 480, height: 270, jpeg: "anBn")
        await store.saveThumbnail(thumbnail, host: "host", projectId: "p")
        let t1 = FakeTurn(threadId: "th", turnId: "t1", at: Date(timeIntervalSince1970: 1_800_000_000))
        t1.user("first").message("one").completed()
        let t2 = FakeTurn(threadId: "th", turnId: "t2", at: Date(timeIntervalSince1970: 1_800_000_060))
        t2.user("second").message("two").completed()
        let latest = RemoteThreadHistory(events: entries(t1), start: 0, hasMore: false)
        let older = RemoteThreadHistory(events: [], start: 0, hasMore: false)
        await store.saveHistory(latest, before: nil, host: "host", projectId: "p", threadId: "th")
        await store.saveHistory(older, before: 10, host: "host", projectId: "p", threadId: "th")
        await store.recordLive(
            RemoteThreadEvents(threadId: "th", events: entries(t2), replace: nil, turnId: nil),
            host: "host", projectId: "p", threadId: "th")
        await store.flush()

        // A new store instance reads the same files, with the live batch merged after the newest page.
        let reloaded = RemoteCacheStore(root: root)
        #expect(await reloaded.loadProjects(host: "host") == [projectOne])
        #expect(await reloaded.loadOpened(host: "host", projectId: "p") == openedOne)
        #expect(await reloaded.loadThumbnail(version: nil, host: "host", projectId: "p") == thumbnail)
        #expect(await reloaded.loadThumbnail(version: "v1", host: "host", projectId: "p") == thumbnail)
        #expect(await reloaded.loadThumbnail(version: "v2", host: "host", projectId: "p") == nil)
        #expect(await reloaded.loadHistory(before: 10, host: "host", projectId: "p", threadId: "th") == older)
        let history = try #require(
            await reloaded.loadHistory(before: nil, host: "host", projectId: "p", threadId: "th"))
        #expect(history.events.map(\.event.turnId) == ["t1", "t1", "t1", "t1", "t2", "t2", "t2", "t2"])
        #expect(await reloaded.loadProjects(host: "other") == nil)
    }

    @Test func dropsTheTurnsTheDesktopWentBackOver() async throws {
        let root = temporaryCacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteCacheStore(root: root)
        let turns = (1...5).map { index in
            FakeTurn(threadId: "th", turnId: "t\(index)", at: Date(timeIntervalSince1970: 1_800_000_000))
                .user("q\(index)").completed()
        }
        // The newest page holds t2 and t3, t4 came live, and t1 is on the page before.
        await store.saveHistory(
            RemoteThreadHistory(events: entries(turns[1]) + entries(turns[2]), start: 3, hasMore: true),
            before: nil, host: "host", projectId: "p", threadId: "th")
        await store.saveHistory(
            RemoteThreadHistory(events: entries(turns[0]), start: 0, hasMore: false),
            before: 3, host: "host", projectId: "p", threadId: "th")
        await store.recordLive(
            RemoteThreadEvents(threadId: "th", events: entries(turns[3])), host: "host", projectId: "p", threadId: "th")

        await store.rewind(to: "t3", host: "host", projectId: "p", threadId: "th")
        for store in [store, RemoteCacheStore(root: root)] {
            let latest = await store.loadHistory(before: nil, host: "host", projectId: "p", threadId: "th")
            #expect(latest?.events == entries(turns[1]))
            // Its position may have moved.
            #expect(await store.loadHistory(before: 3, host: "host", projectId: "p", threadId: "th") == nil)
        }

        // Further back than the newest page: only what comes next is left.
        await store.rewind(to: "t1", host: "host", projectId: "p", threadId: "th")
        await store.recordLive(
            RemoteThreadEvents(threadId: "th", events: entries(turns[4])), host: "host", projectId: "p", threadId: "th")
        #expect(await store.loadHistory(before: nil, host: "host", projectId: "p", threadId: "th")?.events
            == entries(turns[4]))
    }

    @Test func appliesProjectChangesAndUpdatesThreadLists() async {
        let root = temporaryCacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteCacheStore(root: root)
        let second = RemoteProject(
            id: "q", name: "Second", path: "/q.bep", isMissing: false, threadCount: 0, unreadThreadCount: 0,
            agentState: .working, isOpen: false)
        await store.saveProjects([projectOne], host: "host")
        await store.apply(
            RemoteProjectsChanged(changed: [second], removed: [], order: ["q", "p"]), host: "host")
        #expect(await store.loadProjects(host: "host")?.map(\.id) == ["q", "p"])
        await store.apply(
            RemoteProjectsChanged(changed: [], removed: ["p"], order: ["q"]), host: "host")
        #expect(await store.loadProjects(host: "host") == [second])

        await store.saveOpened(openedOne, host: "host", projectId: "p")
        let renamed = RemoteThreadSummary(
            id: "th2", title: "Renamed", provider: "codex", isPinned: false, isArchived: false, isUnread: false,
            state: .working, updatedAt: "2026-12-17T10:00:00Z")
        await store.updateThreads([renamed], host: "host", projectId: "p")
        #expect(await store.loadOpened(host: "host", projectId: "p")?.threads == [renamed])
    }

    @Test func upsertingAProjectPreservesAppliedDeletions() async {
        let root = temporaryCacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteCacheStore(root: root)
        let second = RemoteProject(
            id: "q", name: "Second", path: "/q.bep", isMissing: false, threadCount: 0, unreadThreadCount: 0,
            agentState: .idle, isOpen: false)
        await store.saveProjects([projectOne, second], host: "host")
        await store.apply(
            RemoteProjectsChanged(changed: [], removed: ["q"], order: ["p"]), host: "host")
        let opened = RemoteProject(
            id: "r", name: "Opened", path: "/r.bep", isMissing: false, threadCount: 0, unreadThreadCount: 0,
            agentState: .idle, isOpen: true)
        await store.upsertProject(opened, host: "host")
        #expect(await store.loadProjects(host: "host")?.map(\.id) == ["r", "p"])
    }
}

@Suite(.timeLimit(.minutes(4)))
struct OfflineSourceTests {
    let relay = FakeRelay()
    let host = FakeHost()
    let identity = RemoteIdentity.generate()
    let sleeps = SleepRecorder()

    private func offlineConnection() async throws -> (RemoteRelayClient, RemoteHostConnection, String) {
        let configuration = RemoteRelayConfiguration.bearer(
            baseURL: URL(string: "https://beutl.test")!, deviceName: "iPhone", appVersion: "0.1.0", accessToken: { "t" })
        let relayClient = RemoteRelayClient(
            key: identity.publicKey, configuration: configuration, socketFactory: relay.factory, sleep: sleeps.sleep)
        await relayClient.setActive(true)
        var options = RemoteClientOptions(
            info: RemotePeerInfo(name: "Beutl for iOS", version: "1.0.0"),
            capabilities: ["projects", "threads", "threads.write"])
        options.handshakeTimeout = .seconds(300)
        let fingerprint = await host.publicKey.fingerprint
        let connection = RemoteHostConnection(
            relay: relayClient, identity: identity, hostFingerprint: fingerprint, options: options,
            approvalRetry: .milliseconds(10), sleep: sleeps.sleep)
        await connection.start()
        try await eventually("host offline") { connection.state == .hostOffline }
        return (relayClient, connection, fingerprint)
    }

    @Test func projectAndAgentSourcesServeCachedDataAndRefuseActionsWhileOffline() async throws {
        let (relayClient, connection, fingerprint) = try await offlineConnection()
        let root = temporaryCacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteCacheStore(root: root)
        let latest = RemoteThreadHistory(events: [], start: 0, hasMore: false)
        await store.saveProjects([projectOne], host: fingerprint)
        await store.saveOpened(openedOne, host: fingerprint, projectId: "p")
        let thumbnail = RemoteThumbnail(version: "v1", width: 480, height: 270, jpeg: "anBn")
        await store.saveThumbnail(thumbnail, host: fingerprint, projectId: "p")
        await store.saveHistory(latest, before: nil, host: fingerprint, projectId: "p", threadId: "th")

        let projects = RemoteProjectListSource(connection: connection, cache: store)
        #expect(try await projects.listProjects() == [projectOne])
        #expect(try await projects.thumbnail(id: "p", maxSize: 240, version: nil) == thumbnail)

        let agent = RemoteAgentSource(connection: connection, cache: store)
        #expect(try await agent.openProject(id: "p") == openedOne)
        #expect(try await agent.listThreads(projectId: "p") == [threadOne])
        #expect(try await agent.history(projectId: "p", threadId: "th", before: nil, maxTurns: nil) == latest)
        await #expect(throws: RemoteHostOfflineError.self) {
            _ = try await agent.send(projectId: "p", threadId: "th", text: "hello", frame: nil)
        }
        await connection.stop()
        await relayClient.setActive(false)
    }

    @Test func offlineSourcesFailQuicklyWithoutACache() async throws {
        let (relayClient, connection, _) = try await offlineConnection()
        let root = temporaryCacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteCacheStore(root: root)

        let projects = RemoteProjectListSource(connection: connection, cache: store)
        await #expect(throws: RemoteHostOfflineError.self) {
            _ = try await projects.listProjects()
        }
        let agent = RemoteAgentSource(connection: connection, cache: store)
        await #expect(throws: RemoteHostOfflineError.self) {
            _ = try await agent.openProject(id: "p")
        }
        await #expect(throws: RemoteHostOfflineError.self) {
            _ = try await agent.history(projectId: "p", threadId: "th", before: nil, maxTurns: nil)
        }
        await connection.stop()
        await relayClient.setActive(false)
    }
}
