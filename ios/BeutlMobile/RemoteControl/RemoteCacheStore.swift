import CryptoKit
import Foundation

/// The desktop is not reachable now; cached projects and threads are shown read-only instead.
struct RemoteHostOfflineError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "The desktop is offline. Open Beutl on the desktop to reconnect.")
    }
}

/// Last project lists, opened projects, and thread conversations, kept per host for when the desktop is offline.
///
/// Files live in the app's Application Support directory and are keyed by hashed host, project and thread IDs, so
/// a desktop-supplied ID cannot choose a path. Cache writes and reads fail silently: a missing or unreadable cache
/// only means the screen behaves as it did before caching.
actor RemoteCacheStore {
    static let shared = RemoteCacheStore()

    private struct ThreadEntry: Codable, Sendable {
        var pages: [String: RemoteThreadHistory] = [:]
        var live: [RemoteThreadEvents] = []
        var toolOutputs: [String: RemoteToolOutput] = [:]
    }

    private struct ThreadKey: Hashable {
        let host: String
        let projectId: String
        let threadId: String
    }

    private let root: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var entries: [ThreadKey: ThreadEntry] = [:]
    private var dirtyLive: Set<ThreadKey> = []
    private var liveFlushTask: Task<Void, Never>?

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appending(path: "BeutlMobile", directoryHint: .isDirectory)
            .appending(path: "RemoteCache", directoryHint: .isDirectory)
        self.root = base
    }

    // MARK: Projects

    func saveProjects(_ projects: [RemoteProject], host: String) {
        write(projects, to: projectsFile(host))
    }

    func loadProjects(host: String) -> [RemoteProject]? {
        read([RemoteProject].self, from: projectsFile(host))
    }

    /// Adds or replaces one project in the cached list in one operation, preserving concurrent `apply` changes.
    func upsertProject(_ project: RemoteProject, host: String) {
        let projects = loadProjects(host: host) ?? []
        let merged = [project] + projects.filter { $0.id != project.id }
        write(merged, to: projectsFile(host))
    }

    /// Applies a `projects/changed` notification to the cached list, keeping the order rule the screen uses.
    func apply(_ change: RemoteProjectsChanged, host: String) {
        guard let projects = loadProjects(host: host) else { return }
        var byId = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in change.removed { byId[id] = nil }
        for project in change.changed { byId[project.id] = project }
        var seen = Set<String>()
        var order = change.order.filter { byId[$0] != nil && seen.insert($0).inserted }
        // Keep projects the new order left out, as the model does.
        order += projects.map(\.id).filter { byId[$0] != nil && seen.insert($0).inserted }
        order += change.changed.map(\.id).filter { byId[$0] != nil && seen.insert($0).inserted }
        write(order.compactMap { byId[$0] }, to: projectsFile(host))
    }

    // MARK: Opened projects and thread lists

    func saveOpened(_ opened: RemoteProjectOpened, host: String, projectId: String) {
        write(opened, to: openedFile(host, projectId))
    }

    func loadOpened(host: String, projectId: String) -> RemoteProjectOpened? {
        read(RemoteProjectOpened.self, from: openedFile(host, projectId))
    }

    func updateThreads(_ threads: [RemoteThreadSummary], host: String, projectId: String) {
        guard var opened = loadOpened(host: host, projectId: projectId) else { return }
        opened.threads = threads
        write(opened, to: openedFile(host, projectId))
    }

    // MARK: Thumbnails

    func saveThumbnail(_ thumbnail: RemoteThumbnail, host: String, projectId: String) {
        guard thumbnail.jpeg != nil else { return }
        write(thumbnail, to: thumbnailFile(host, projectId))
    }

    func loadThumbnail(version: String?, host: String, projectId: String) -> RemoteThumbnail? {
        guard let thumbnail = read(RemoteThumbnail.self, from: thumbnailFile(host, projectId)) else { return nil }
        if let version, version != thumbnail.version { return nil }
        return thumbnail
    }

    // MARK: Thread conversations

    func saveHistory(
        _ history: RemoteThreadHistory, before: Int?, host: String, projectId: String, threadId: String
    ) {
        guard var entry = readEntry(host: host, projectId: projectId, threadId: threadId) else {
            var created = ThreadEntry()
            created.pages[pageKey(before)] = history
            if before == nil { created.live = [] }
            store(created, host: host, projectId: projectId, threadId: threadId)
            return
        }
        entry.pages[pageKey(before)] = history
        // A fresh newest page replaces the old page and the live events it may already contain.
        if before == nil { entry.live = [] }
        store(entry, host: host, projectId: projectId, threadId: threadId)
    }

    func loadHistory(before: Int?, host: String, projectId: String, threadId: String) -> RemoteThreadHistory? {
        guard let entry = readEntry(host: host, projectId: projectId, threadId: threadId) else { return nil }
        if let before { return entry.pages[String(before)] }
        guard let latest = entry.pages[pageKey(nil)] else { return nil }
        guard !entry.live.isEmpty else { return latest }
        return Self.page(latest, with: Self.turns(latest, entry.live))
    }

    /// The newest page with the live events that arrived after it was stored.
    private static func turns(_ latest: RemoteThreadHistory, _ live: [RemoteThreadEvents]) -> AgentTranscript {
        var transcript = AgentTranscript()
        transcript.merge(newest: [latest], live: [])
        for batch in live { transcript.apply(batch) }
        return transcript
    }

    private static func page(_ latest: RemoteThreadHistory, with transcript: AgentTranscript) -> RemoteThreadHistory {
        RemoteThreadHistory(
            events: transcript.turns.flatMap(\.events), start: latest.start, hasMore: latest.hasMore)
    }

    /// Drops a turn the desktop went back to and every later one. The pages before the newest go as well: the positions
    /// they are stored under have moved, and the history is read again after a rewind.
    func rewind(to turnId: String, host: String, projectId: String, threadId: String) {
        guard var entry = readEntry(host: host, projectId: projectId, threadId: threadId) else { return }
        let latest = entry.pages[pageKey(nil)]
        entry.pages = [:]
        if let latest {
            var transcript = Self.turns(latest, entry.live)
            transcript.rewind(to: turnId)
            if !transcript.turns.isEmpty { entry.pages[pageKey(nil)] = Self.page(latest, with: transcript) }
        }
        entry.live = []
        store(entry, host: host, projectId: projectId, threadId: threadId)
    }

    func recordLive(
        _ events: RemoteThreadEvents, host: String, projectId: String, threadId: String
    ) {
        var entry = readEntry(host: host, projectId: projectId, threadId: threadId) ?? ThreadEntry()
        entry.live.append(events)
        // Keep the offline copy bounded; recent turns are what a user reads on the phone.
        if entry.live.count > 500 { entry.live.removeFirst(entry.live.count - 500) }
        let key = ThreadKey(host: host, projectId: projectId, threadId: threadId)
        entries[key] = entry
        dirtyLive.insert(key)
        if liveFlushTask == nil {
            liveFlushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                await self?.flushLive()
            }
        }
    }

    func saveToolOutput(
        _ output: RemoteToolOutput, host: String, projectId: String, threadId: String, toolCallId: String
    ) {
        var entry = readEntry(host: host, projectId: projectId, threadId: threadId) ?? ThreadEntry()
        entry.toolOutputs[toolCallId] = output
        store(entry, host: host, projectId: projectId, threadId: threadId)
    }

    func loadToolOutput(
        host: String, projectId: String, threadId: String, toolCallId: String
    ) -> RemoteToolOutput? {
        readEntry(host: host, projectId: projectId, threadId: threadId)?.toolOutputs[toolCallId]
    }

    // MARK: Files

    private func pageKey(_ before: Int?) -> String {
        before.map(String.init) ?? "latest"
    }

    private func readEntry(host: String, projectId: String, threadId: String) -> ThreadEntry? {
        let key = ThreadKey(host: host, projectId: projectId, threadId: threadId)
        if let entry = entries[key] { return entry }
        guard let entry = read(ThreadEntry.self, from: threadFile(host, projectId, threadId)) else { return nil }
        entries[key] = entry
        return entry
    }

    /// Stores a changed thread entry now; a pending debounced live write is superseded by it.
    private func store(_ entry: ThreadEntry, host: String, projectId: String, threadId: String) {
        let key = ThreadKey(host: host, projectId: projectId, threadId: threadId)
        entries[key] = entry
        dirtyLive.remove(key)
        write(entry, to: threadFile(host, projectId, threadId))
    }

    /// Writes the live additions now instead of waiting for the debounce; call when leaving or pausing.
    func flush() {
        liveFlushTask?.cancel()
        liveFlushTask = nil
        flushLive()
    }

    private func flushLive() {
        liveFlushTask = nil
        let pending = dirtyLive
        dirtyLive.removeAll()
        for key in pending {
            guard let entry = entries[key] else { continue }
            write(entry, to: threadFile(key.host, key.projectId, key.threadId))
        }
    }

    private func projectsFile(_ host: String) -> URL {
        hostDirectory(host).appending(path: "projects.json")
    }

    private func openedFile(_ host: String, _ projectId: String) -> URL {
        hostDirectory(host).appending(path: "opened", directoryHint: .isDirectory)
            .appending(path: "\(digest(projectId)).json")
    }

    private func threadFile(_ host: String, _ projectId: String, _ threadId: String) -> URL {
        hostDirectory(host).appending(path: "threads", directoryHint: .isDirectory)
            .appending(path: "\(digest(projectId))-\(digest(threadId)).json")
    }

    private func thumbnailFile(_ host: String, _ projectId: String) -> URL {
        hostDirectory(host).appending(path: "thumbnails", directoryHint: .isDirectory)
            .appending(path: "\(digest(projectId)).json")
    }

    private func hostDirectory(_ host: String) -> URL {
        root.appending(path: digest(host), directoryHint: .isDirectory)
    }

    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(value).write(to: url, options: .atomic)
        } catch {
            // A failed cache write must not break the live connection or the screen.
        }
    }
}
