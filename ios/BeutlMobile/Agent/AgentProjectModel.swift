import Foundation
import Observation

/// The state behind a project's agent screen: the project held open on the desktop and its threads.
@MainActor
@Observable
final class AgentProjectModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let projectId: String
    @ObservationIgnored let source: any AgentSource

    private(set) var loadState: LoadState = .loading
    private(set) var opened: RemoteProjectOpened?
    /// The threads, pinned first, then by their latest activity.
    private(set) var threads: [RemoteThreadSummary] = []
    /// The desktop listed at most 100 threads; there are more.
    private(set) var hasMoreThreads = false
    /// The thread shown beside the list on an iPad.
    var selectedThreadId: String?
    /// The thread being started beside the list on an iPad, in place of the selected one.
    private(set) var newThread: AgentNewThreadModel?

    /// One model per thread opened, kept while the screen lives so going back and forth keeps its conversation.
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private var threadModels: [String: AgentThreadModel] = [:]

    init(projectId: String, source: any AgentSource) {
        self.projectId = projectId
        self.source = source
    }

    /// Opens the project on the desktop and follows its thread list until the task is cancelled, then closes it.
    func run() async {
        let changes = await source.threadListChanges(projectId: projectId)
        await openIfNeeded()
        for await _ in changes {
            await refreshThreads()
        }
        // The task is cancelled: leave the project, outside the cancelled task so the request goes out.
        let source = source, projectId = projectId
        Task.detached { await source.closeProject(id: projectId) }
    }

    /// Opens the project unless it is open or opening.
    func openIfNeeded() async {
        guard opened == nil, !isOpening else { return }
        await open()
    }

    func open() async {
        isOpening = true
        defer { isOpening = false }
        do {
            let result = try await source.openProject(id: projectId)
            opened = result
            setThreads(result.threads)
            hasMoreThreads = result.moreThreads ?? false
            loadState = .loaded
        } catch is CancellationError {
        } catch {
            if opened == nil { loadState = .failed(error.localizedDescription) }
        }
    }

    /// Opens the project again, which also lists its threads. Opening is idempotent on the desktop (the phone joins
    /// the loaded project), and a new session after `resumed: false` needs its own open to hold the project.
    func refreshThreads() async {
        await open()
    }

    func threadModel(for threadId: String) -> AgentThreadModel {
        if let model = threadModels[threadId] { return model }
        let model = AgentThreadModel(projectId: projectId, threadId: threadId, source: source)
        threadModels[threadId] = model
        return model
    }

    /// A draft of a new thread, for the screen that starts one.
    func makeNewThread() -> AgentNewThreadModel {
        AgentNewThreadModel(projectId: projectId, source: source)
    }

    /// Shows a new thread's draft beside the list on an iPad.
    func beginNewThread() {
        if newThread == nil { newThread = makeNewThread() }
        selectedThreadId = nil
    }

    /// The draft beside the list became a thread, or another thread was chosen.
    func endNewThread(selecting threadId: String?) {
        newThread = nil
        if let threadId { selectedThreadId = threadId }
    }

    func thread(_ id: String) -> RemoteThreadSummary? {
        threads.first { $0.id == id }
    }

    private func setThreads(_ list: [RemoteThreadSummary]) {
        threads = list.filter { !$0.isArchived }.sorted(by: Self.order)
        if let selected = selectedThreadId, thread(selected) == nil { selectedThreadId = nil }
    }

    /// Pinned first, then the latest activity first; ties by title.
    static func order(_ a: RemoteThreadSummary, _ b: RemoteThreadSummary) -> Bool {
        if a.isPinned != b.isPinned { return a.isPinned }
        let da = AgentThreadRow.lastActivity(a), db = AgentThreadRow.lastActivity(b)
        if da != db { return (da ?? .distantPast) > (db ?? .distantPast) }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
}

/// What a row of the thread list shows, worked out from a ``RemoteThreadSummary``.
struct AgentThreadRow: Identifiable, Hashable, Sendable {
    let thread: RemoteThreadSummary

    var id: String { thread.id }
    var title: String { thread.title.isEmpty ? String(localized: "New Thread") : thread.title }
    var isUnread: Bool { thread.isUnread }
    var isPinned: Bool { thread.isPinned }

    var badge: ProjectRow.Badge {
        switch thread.state {
        case .working: .working
        case .needsApproval: .needsApproval
        case .idle: .idle
        }
    }

    /// "Claude · claude-opus-5-5".
    var providerLine: String {
        [AgentProvider.displayName(thread.provider), thread.model].compactMap(\.self).joined(separator: " · ")
    }

    var lastActivity: Date? { Self.lastActivity(thread) }

    static func lastActivity(_ thread: RemoteThreadSummary) -> Date? {
        ProjectRow.parseDate(thread.lastActivityAt ?? thread.updatedAt)
    }
}
