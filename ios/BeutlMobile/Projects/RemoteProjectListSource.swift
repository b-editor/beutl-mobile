import Foundation

/// The `projects` methods (b-editor/beutl `docs/remote-control/README.md`, "Projects").
enum RemoteProjectMethods {
    static let capability = "projects"
    static let list = "projects/list"
    static let thumbnail = "projects/thumbnail"
    static let changed = "projects/changed"
}

/// The project creation methods (`projects.create`), which extend `projects`.
enum RemoteProjectCreateMethods {
    static let capability = "projects.create"
    static let templates = "projects/templates"
    static let create = "projects/create"
}

/// The hosted repository methods (`projects.hosted`), which extend `projects`.
enum RemoteHostedRepositoryMethods {
    static let capability = "projects.hosted"
    static let list = "projects/hosted"
    static let open = "projects/hosted/open"
}

/// The desktop's Beutl does not list projects to phones; it is older than this app.
struct RemoteProjectsUnsupportedError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Update Beutl on the desktop to see its projects here.")
    }
}

/// A ``ProjectListSource`` on one desktop's ``RemoteHostConnection``.
///
/// Requests wait until the connection is on a session, so the list loads once the desktop comes online or approves
/// this phone. When the desktop starts a new session in place of the earlier one (`resumed: false`), the host has
/// forgotten that this phone listed its projects and sends no more `projects/changed`, so the source lists them
/// again and hands the difference to ``changes()`` as one change.
actor RemoteProjectListSource: ProjectListSource {
    nonisolated let connection: RemoteHostConnection
    /// The IDs the screen holds: from the last list and the changes after it.
    private var known: Set<String> = []
    private let retryDelay: Duration
    private let cache: RemoteCacheStore?

    init(
        connection: RemoteHostConnection, retryDelay: Duration = .milliseconds(200),
        cache: RemoteCacheStore? = nil
    ) {
        self.connection = connection
        self.retryDelay = retryDelay
        self.cache = cache
    }

    func listProjects() async throws -> [RemoteProject] {
        do {
            let result = try await call(RemoteProjectMethods.list, params: nil)
            let list = try decode(RemoteProjectList.self, from: result, method: RemoteProjectMethods.list)
            known = Set(list.projects.map(\.id))
            await cache?.saveProjects(list.projects, host: connection.hostFingerprint)
            return list.projects
        } catch is RemoteHostOfflineError {
            guard let cached = await cache?.loadProjects(host: connection.hostFingerprint) else {
                throw RemoteHostOfflineError()
            }
            known = Set(cached.map(\.id))
            return cached
        }
    }

    func thumbnail(id: String, maxSize: Int, version: String?) async throws -> RemoteThumbnail {
        do {
            let params = try JSONValue.encode(RemoteThumbnailParams(id: id, maxSize: maxSize, version: version))
            let result = try await call(RemoteProjectMethods.thumbnail, params: params)
            let thumbnail = try decode(RemoteThumbnail.self, from: result, method: RemoteProjectMethods.thumbnail)
            await cache?.saveThumbnail(thumbnail, host: connection.hostFingerprint, projectId: id)
            return thumbnail
        } catch is RemoteHostOfflineError {
            guard let cached = await cache?.loadThumbnail(
                version: version, host: connection.hostFingerprint, projectId: id)
            else { throw RemoteHostOfflineError() }
            return cached
        }
    }

    func changes() async -> AsyncStream<RemoteProjectsChanged> {
        // Both subscriptions start now, so nothing after this call is missed.
        let events = AsyncQueue<Event>()
        let notifications = connection.notifications()
        let states = connection.states()
        let forwarders = [
            Task {
                for await notification in notifications where notification.method == RemoteProjectMethods.changed {
                    events.push(.notification(notification))
                }
            },
            Task {
                var first = true
                var wasOffline = false
                for await state in states {
                    defer { first = false }
                    switch state {
                    case .hostOffline, .waitingForRelay:
                        wasOffline = true
                    case .connected(let info):
                        if !first, info.needsResync || wasOffline { events.push(.resync) }
                        wasOffline = false
                    default:
                        break
                    }
                }
            },
        ]
        let (stream, continuation) = AsyncStream.makeStream(of: RemoteProjectsChanged.self)
        // One event at a time: a change that arrives while the list is fetched again is newer than that list.
        let consumer = Task {
            while let event = await events.next() {
                switch event {
                case .notification(let notification):
                    guard let change = try? notification.decodeParams(as: RemoteProjectsChanged.self) else { continue }
                    track(change)
                    await cache?.apply(change, host: connection.hostFingerprint)
                    continuation.yield(change)
                case .resync:
                    // A timeout on the new session's list leaves the old list on screen; try again until the
                    // desktop answers, another resync arrives or the stream ends. Pull-to-refresh still works.
                    while !Task.isCancelled {
                        do {
                            continuation.yield(try await resync())
                            break
                        } catch is RemoteRequestTimeoutError {
                            do { try await Task.sleep(for: retryDelay) } catch { break }
                        } catch {
                            break
                        }
                    }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            for task in forwarders { task.cancel() }
            consumer.cancel()
            events.finish()
        }
        return stream
    }

    func templates() async throws -> [RemoteProjectTemplate] {
        let result = try await call(
            RemoteProjectCreateMethods.templates, params: nil, capability: RemoteProjectCreateMethods.capability)
        return try decode(RemoteProjectTemplates.self, from: result, method: RemoteProjectCreateMethods.templates)
            .templates
    }

    func createProject(templateId: String, name: String?) async throws -> RemoteProject {
        let params = try JSONValue.encode(RemoteProjectCreateParams(templateId: templateId, name: name))
        let result = try await call(
            RemoteProjectCreateMethods.create, params: params, capability: RemoteProjectCreateMethods.capability,
            retry: false)
        let created = try decode(RemoteProjectCreated.self, from: result, method: RemoteProjectCreateMethods.create)
        known.insert(created.project.id)
        if let cache {
            let existing = await cache.loadProjects(host: connection.hostFingerprint) ?? []
            let merged = [created.project] + existing.filter { $0.id != created.project.id }
            await cache.saveProjects(merged, host: connection.hostFingerprint)
        }
        return created.project
    }

    func hostedRepositories() async throws -> [RemoteHostedRepository] {
        let result = try await call(
            RemoteHostedRepositoryMethods.list, params: nil,
            capability: RemoteHostedRepositoryMethods.capability)
        return try decode(RemoteHostedRepositories.self, from: result, method: RemoteHostedRepositoryMethods.list)
            .repositories
    }

    func openHostedRepository(id: String) async throws -> RemoteProjectOpened {
        let params = try JSONValue.encode(RemoteHostedRepositoryOpenParams(repositoryId: id))
        let result = try await call(
            RemoteHostedRepositoryMethods.open, params: params,
            capability: RemoteHostedRepositoryMethods.capability, retry: false)
        let opened = try decode(
            RemoteProjectOpened.self, from: result, method: RemoteHostedRepositoryMethods.open)
        known.insert(opened.project.id)
        if let cache {
            let existing = await cache.loadProjects(host: connection.hostFingerprint) ?? []
            let merged = [opened.project] + existing.filter { $0.id != opened.project.id }
            await cache.saveProjects(merged, host: connection.hostFingerprint)
        }
        return opened
    }

    private enum Event: Sendable {
        case notification(RemoteNotification)
        case resync
    }

    private func track(_ change: RemoteProjectsChanged) {
        known.subtract(change.removed)
        known.formUnion(change.changed.map(\.id))
    }

    /// Lists the projects again and describes the new list as a change from what the screen holds.
    private func resync() async throws -> RemoteProjectsChanged {
        let previous = known
        let projects = try await listProjects()
        let ids = projects.map(\.id)
        return RemoteProjectsChanged(changed: projects, removed: previous.subtracting(ids).sorted(), order: ids)
    }

    /// Sends a request once the connection is on a session. A session that ends before it answers is tried again on
    /// the next one.
    private func call(
        _ method: String, params: JSONValue?,
        capability: String = RemoteProjectMethods.capability, retry: Bool = true
    ) async throws -> JSONValue {
        while true {
            try await waitUntilConnected()
            if let session = await connection.session, await !session.isClosed {
                guard await session.supports(capability) else { throw RemoteProjectsUnsupportedError() }
                do {
                    return try await session.request(method, params: params)
                } catch let error as RemoteSessionClosedError {
                    if !retry { throw error }
                }
            }
            if !retry { throw RemoteNotConnectedError() }
            // The state still says connected while the connection moves to a new session.
            try await Task.sleep(for: retryDelay)
        }
    }

    private func waitUntilConnected() async throws {
        for await state in connection.states() {
            if case .connected = state { return }
            if case .rejected(let reason) = state { throw RemoteRejectedError(reason: reason) }
            switch state {
            case .hostOffline, .waitingForRelay, .stopped:
                throw RemoteHostOfflineError()
            default:
                break
            }
        }
        try Task.checkCancellation()
        throw RemoteNotConnectedError()
    }

    private func decode<T: Decodable>(_ type: T.Type, from value: JSONValue, method: String) throws -> T {
        do {
            return try JSONValue.decode(type, from: value)
        } catch {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "\(method) returned an unexpected result.")
        }
    }
}

/// The source while no desktop is chosen: no projects.
struct EmptyProjectListSource: ProjectListSource {
    func listProjects() async throws -> [RemoteProject] { [] }

    func thumbnail(id: String, maxSize: Int, version: String?) async throws -> RemoteThumbnail {
        throw RemoteNotConnectedError()
    }

    func changes() async -> AsyncStream<RemoteProjectsChanged> {
        AsyncStream { $0.finish() }
    }
}
