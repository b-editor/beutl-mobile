import Foundation
import Observation

/// The state behind a project's agent screen: the project held open on the desktop, its threads and the one shown.
@MainActor
@Observable
final class AgentProjectModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    /// What the screen shows: a thread, or the draft of a new one.
    enum Selection: Equatable {
        case thread(String)
        case newThread
    }

    let projectId: String
    @ObservationIgnored let source: any AgentSource

    private(set) var loadState: LoadState = .loading
    private(set) var opened: RemoteProjectOpened?
    /// The threads, pinned first, then by their latest activity.
    private(set) var threads: [RemoteThreadSummary] = []
    /// The desktop listed at most 100 threads; there are more.
    private(set) var hasMoreThreads = false
    /// The thread shown, or the new thread's draft. Nil until the threads are listed.
    private(set) var selection: Selection?
    /// The draft shown while ``selection`` is ``Selection/newThread``.
    private(set) var newThread: AgentNewThreadModel?
    /// The thread to show first, such as one restored at launch, in place of the most recent one.
    @ObservationIgnored private var requestedThreadId: String?

    /// One model per thread opened, kept while the screen lives so going back and forth keeps its conversation.
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private var threadModels: [String: AgentThreadModel] = [:]

    init(projectId: String, source: any AgentSource, threadId: String? = nil) {
        self.projectId = projectId
        self.source = source
        requestedThreadId = threadId
    }

    /// The ID of the thread shown, unless a new thread's draft is.
    var selectedThreadId: String? {
        if case .thread(let id) = selection { id } else { nil }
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

    /// Shows a thread in place of the one shown.
    func select(threadId: String) {
        newThread = nil
        selection = .thread(threadId)
    }

    /// Shows a new thread's draft, keeping the draft already started.
    func beginNewThread() {
        if newThread == nil { newThread = makeNewThread() }
        selection = .newThread
    }

    func thread(_ id: String) -> RemoteThreadSummary? {
        threads.first { $0.id == id }
    }

    /// Whether an agent works on the project, or waits for an approval in the middle of its work.
    var agentWorks: Bool { threads.contains { $0.state != .idle } }

    // MARK: The preview's composer

    /// Where the preview's composer sends: what the agent screen shows.
    enum ComposerTarget: Equatable {
        /// The thread shown.
        case thread(String)
        /// The new thread's draft shown, started on its chosen model.
        case newThread
        /// Nothing yet: typing begins a new thread's draft.
        case noThread
    }

    var composerTarget: ComposerTarget {
        switch selection {
        case .thread(let id): .thread(id)
        case .newThread where newThread != nil: .newThread
        case .newThread, nil: .noThread
        }
    }

    /// The preview composer's text: the unsent draft of what the agent screen shows, so switching between the screens,
    /// or to another thread, keeps it with its thread.
    var composerDraft: String {
        get {
            switch composerTarget {
            case .thread(let id): threadModel(for: id).draft
            case .newThread: newThread?.draft ?? ""
            case .noThread: ""
            }
        }
        set {
            switch composerTarget {
            case .thread(let id): threadModel(for: id).draft = newValue
            case .newThread: newThread?.draft = newValue
            case .noThread:
                guard !newValue.isEmpty else { return }
                beginNewThread()
                newThread?.draft = newValue
            }
        }
    }

    /// The frame attached to what the preview composer sends, kept with the target like its draft.
    var composerFrame: RemoteFrameAttachment? {
        get {
            switch composerTarget {
            case .thread(let id): threadModel(for: id).frame
            case .newThread: newThread?.frame
            case .noThread: nil
            }
        }
        set {
            switch composerTarget {
            case .thread(let id): threadModel(for: id).frame = newValue
            case .newThread: newThread?.frame = newValue
            case .noThread:
                guard newValue != nil else { return }
                beginNewThread()
                newThread?.frame = newValue
            }
        }
    }

    /// The photo or video attached to what the preview composer sends, kept with the target like its draft.
    var composerMaterial: RemoteMaterial? {
        get {
            switch composerTarget {
            case .thread(let id): threadModel(for: id).material
            case .newThread: newThread?.material
            case .noThread: nil
            }
        }
        set {
            switch composerTarget {
            case .thread(let id): threadModel(for: id).material = newValue
            case .newThread: newThread?.material = newValue
            case .noThread:
                guard newValue != nil else { return }
                beginNewThread()
                newThread?.material = newValue
            }
        }
    }

    var composerIsUploadingMaterial: Bool {
        switch composerTarget {
        case .thread(let id): threadModel(for: id).isUploadingMaterial
        case .newThread: newThread?.isUploadingMaterial ?? false
        case .noThread: false
        }
    }

    /// Imports a picked photo or video into the project's materials for the target captured when the picker opened.
    func attachComposerMedia(fileURL: URL, target: ComposerTarget? = nil,
                             draft capturedDraft: AgentNewThreadModel? = nil) async {
        switch target ?? composerTarget {
        case .thread(let id):
            await threadModel(for: id).attachMedia(fileURL: fileURL)
        case .newThread:
            if let draft = capturedDraft ?? newThread, draft === newThread { await draft.attachMedia(fileURL: fileURL) }
        case .noThread:
            if target == nil || composerTarget == .noThread {
                beginNewThread()
                if let draft = newThread { await draft.attachMedia(fileURL: fileURL) }
            }
        }
    }

    func setComposerError(_ message: String) {
        switch composerTarget {
        case .thread(let id): threadModel(for: id).actionError = message
        case .newThread: newThread?.actionError = message
        case .noThread: break
        }
    }

    /// Sends the preview composer's text to what the agent screen shows, as its own composer would: to the thread
    /// shown, or by starting the new thread's draft. Returns the screen to show next: the agent once the message is
    /// sent, so its reply can be watched; the preview when the desktop refused it, with the text kept and the reason
    /// on the target's ``AgentThreadModel/actionError`` or ``AgentNewThreadModel/actionError``.
    func sendFromComposer() async -> ProjectMode {
        switch composerTarget {
        case .thread(let id):
            return await threadModel(for: id).send() ? .agent : .preview
        case .newThread:
            guard let draft = newThread, let id = await draft.start(in: self) else { return .preview }
            // Only while this draft is still the one shown: a later draft keeps its unsent text.
            if newThread === draft {
                let leftoverDraft = draft.draft
                let leftoverFrame = draft.frame
                let leftoverMaterial = draft.material
                select(threadId: id)
                if !leftoverDraft.isEmpty { threadModel(for: id).draft = leftoverDraft }
                if let leftoverFrame { threadModel(for: id).frame = leftoverFrame }
                if let leftoverMaterial { threadModel(for: id).material = leftoverMaterial }
            }
            // The thread exists even when its first message was refused; the thread keeps the message and says why.
            return threadModel(for: id).actionError == nil ? .agent : .preview
        case .noThread:
            return .preview
        }
    }

    private func setThreads(_ list: [RemoteThreadSummary]) {
        let listed = threads
        threads = list.filter { !$0.isArchived }.sorted(by: Self.order)
        // A thread just started may not be listed yet: give up on the thread shown only when it was listed and is gone.
        if let selected = selectedThreadId, listed.contains(where: { $0.id == selected }), thread(selected) == nil {
            selection = nil
        }
        if selection == nil {
            switch Self.firstSelection(threads: threads, requested: requestedThreadId) {
            case .thread(let id): select(threadId: id)
            case .newThread: beginNewThread()
            }
            requestedThreadId = nil
        }
    }

    /// What a project opens on: the thread asked for, else the first thread (pinned first, then the most recent), else
    /// a new thread's draft.
    static func firstSelection(threads: [RemoteThreadSummary], requested: String?) -> Selection {
        if let requested, threads.contains(where: { $0.id == requested }) { return .thread(requested) }
        if let first = threads.first { return .thread(first.id) }
        return .newThread
    }

    /// Pinned first, then the latest activity first; ties by title.
    static func order(_ a: RemoteThreadSummary, _ b: RemoteThreadSummary) -> Bool {
        if a.isPinned != b.isPinned { return a.isPinned }
        let da = AgentThreadRow.lastActivity(a), db = AgentThreadRow.lastActivity(b)
        if da != db { return (da ?? .distantPast) > (db ?? .distantPast) }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
}

/// What the title menu shows of a thread, worked out from a ``RemoteThreadSummary``.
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
