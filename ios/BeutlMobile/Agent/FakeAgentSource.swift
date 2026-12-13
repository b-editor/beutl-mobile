import Foundation

/// An ``AgentSource`` with threads held in memory, for previews, screenshots and tests.
///
/// History pages follow the desktop's rules: the newest turns first, at most `maxTurns`, and a page cut inside a
/// turn when it holds more than ``maxPageEvents`` events.
actor FakeAgentSource: AgentSource {
    struct Thread: Sendable {
        var summary: RemoteThreadSummary
        var events: [AgentTimelineEvent]
        var isRunning = false
    }

    /// An action the phone took, as the fake recorded it.
    enum Action: Equatable, Sendable {
        case create(providerId: String, model: String?, effort: String?)
        case send(threadId: String, text: String)
        case respond(requestId: String, decision: RemotePermissionDecision)
        case answer(requestId: String, answers: [String: [String]])
        case cancel(threadId: String)
    }

    private var projects: [String: RemoteProject]
    private var threads: [String: [Thread]]
    private var subscribers: [UUID: (thread: String, continuation: AsyncStream<AgentThreadUpdate>.Continuation)] = [:]
    private var listWatchers: [UUID: (project: String, continuation: AsyncStream<Void>.Continuation)] = [:]

    /// The most events a page holds; a larger turn is cut at its start, as the desktop does with a full message.
    var maxPageEvents = Int.max
    /// When set, `threads/history` throws it.
    var historyError: (any Error)?
    /// How many more `threads/history` requests throw ``historyError`` before it clears; nil while it stays.
    private var historyFailuresLeft: Int?
    /// How long `threads/history` takes to answer, as a desktop over the relay does.
    private let historyDelay: Duration
    private var isHoldingHistory = false
    private var heldHistory: [CheckedContinuation<Void, Never>] = []
    private(set) var openCount = 0
    private(set) var closeCount = 0
    private(set) var subscribeCount = 0
    private(set) var historyRequests: [RemoteThreadHistoryParams] = []
    /// The actions taken, in order.
    private(set) var actions: [Action] = []
    /// The providers `agents/providers` lists.
    var agentProviders: RemoteAgentProviders
    /// When set, the next action throws it instead of running, as a desktop that refuses it.
    var actionError: (any Error)?
    /// When set, an action waits until ``releaseActions()``, as a slow desktop.
    private var isHoldingActions = false
    private var heldActions: [CheckedContinuation<Void, Never>] = []
    private var createdThreads = 0
    private var startedTurns = 0

    init(projects: [RemoteProject] = [], threads: [String: [Thread]] = [:],
         providers: RemoteAgentProviders = FakeAgentSource.sampleProviders, historyDelay: Duration = .zero,
         maxPageEvents: Int = .max) {
        self.historyDelay = historyDelay
        self.maxPageEvents = maxPageEvents
        self.projects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.threads = threads
        self.agentProviders = providers
    }

    // MARK: AgentSource

    func openProject(id: String) async throws -> RemoteProjectOpened {
        openCount += 1
        guard let project = projects[id] else { throw RemoteRPCError(code: -32010, message: "The project is not in the list.") }
        let scene = project.scene.map {
            RemoteSceneInfo(path: "Main.scene", name: "Main", width: $0.width, height: $0.height,
                            frameRate: $0.frameRate, duration: $0.duration)
        }
        // A second, shorter scene, as FakePreviewSource plays.
        let intro = scene.map {
            RemoteSceneInfo(path: "Scenes/Intro.scene", name: "Intro", width: $0.width, height: $0.height,
                            frameRate: $0.frameRate, duration: 12)
        }
        return RemoteProjectOpened(
            project: project, joined: project.isOpen, scenes: [scene, intro].compactMap(\.self),
            threads: (threads[id] ?? []).map(\.summary), previewScene: scene?.path, moreThreads: false)
    }

    func closeProject(id: String) async {
        closeCount += 1
    }

    func listThreads(projectId: String) async throws -> [RemoteThreadSummary] {
        (threads[projectId] ?? []).map(\.summary)
    }

    func history(projectId: String, threadId: String, before: Int?, maxTurns: Int?) async throws
        -> RemoteThreadHistory
    {
        historyRequests.append(RemoteThreadHistoryParams(
            projectId: projectId, threadId: threadId, before: before, maxTurns: maxTurns))
        if isHoldingHistory {
            await withCheckedContinuation { heldHistory.append($0) }
        }
        if historyDelay > .zero {
            try await Task.sleep(for: historyDelay)
        }
        if let historyError {
            if let left = historyFailuresLeft {
                historyFailuresLeft = left - 1
                if left <= 1 {
                    self.historyError = nil
                    historyFailuresLeft = nil
                }
            }
            throw historyError
        }
        let events = thread(projectId, threadId)?.events ?? []
        let before = min(max(before ?? events.count, 0), events.count)
        let (entries, start) = Self.page(events, before: before, maxTurns: min(max(maxTurns ?? 10, 1), 50),
                                         maxEvents: maxPageEvents)
        return RemoteThreadHistory(events: entries, start: start, hasMore: start > 0)
    }

    func subscribe(projectId: String, threadId: String) async -> AsyncStream<AgentThreadUpdate> {
        subscribeCount += 1
        let (stream, continuation) = AsyncStream.makeStream(of: AgentThreadUpdate.self)
        let key = UUID()
        subscribers[key] = (threadId, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(key) }
        }
        sendLatestTurn(projectId: projectId, threadId: threadId, to: continuation)
        return stream
    }

    func toolOutput(projectId: String, threadId: String, toolCallId: String) async throws -> RemoteToolOutput {
        let events = thread(projectId, threadId)?.events ?? []
        var input: JSONValue?
        var outputs: [RemoteToolOutputPart] = []
        var found = false
        for event in events {
            if case .toolCallStarted(let started) = event, started.toolCallId == toolCallId {
                input = started.input
                found = true
            }
            if case .toolCallCompleted(let completed) = event, completed.toolCallId == toolCallId {
                outputs = completed.outputs ?? []
                found = true
            }
        }
        guard found else { throw RemoteRPCError(code: -32016, message: "The tool call is not in the thread.") }
        return RemoteToolOutput(outputs: outputs, isComplete: true, input: input)
    }

    func threadListChanges(projectId: String) async -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let key = UUID()
        listWatchers[key] = (projectId, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListWatcher(key) }
        }
        return stream
    }

    // MARK: Acting on threads

    func providers() async throws -> RemoteAgentProviders {
        try await takeAction()
        return agentProviders
    }

    func createThread(projectId: String, providerId: String, model: String?, reasoningEffort: String?) async throws
        -> String
    {
        try await takeAction()
        actions.append(.create(providerId: providerId, model: model, effort: reasoningEffort))
        createdThreads += 1
        let id = "new-thread-\(createdThreads)"
        let provider = agentProviders.providers.first { $0.id == providerId }
        let summary = RemoteThreadSummary(
            id: id, title: "", provider: providerId, isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: Date.now.formatted(.iso8601),
            model: model ?? provider?.models.first { $0.isDefault == true }?.id ?? provider?.models.first?.id)
        setThreads((threads[projectId] ?? []) + [Thread(summary: summary, events: [])], projectId: projectId)
        return id
    }

    /// Starts a turn with the message, or queues it behind the running turn (which the fake never starts).
    func send(projectId: String, threadId: String, text: String) async throws -> RemoteThreadSent {
        try await takeAction()
        guard let thread = thread(projectId, threadId) else { throw Self.noThread }
        actions.append(.send(threadId: threadId, text: text))
        if thread.isRunning { return RemoteThreadSent(isQueued: true) }
        startedTurns += 1
        let turn = FakeTurn(threadId: threadId, turnId: "sent-\(startedTurns)", at: .now)
        turn.user(text)
        send(turn.events, projectId: projectId, threadId: threadId)
        return RemoteThreadSent(turnId: turn.turnId)
    }

    /// Resolves a waiting permission; one that waits no more is refused with `-32018`, as the desktop does.
    func respondPermission(projectId: String, threadId: String, requestId: String,
                           decision: RemotePermissionDecision) async throws
    {
        try await takeAction()
        actions.append(.respond(requestId: requestId, decision: decision))
        guard let waiting = waitingTurn(projectId, threadId, requestId) else { throw Self.alreadyAnswered }
        send([.permissionResolved(AgentPermissionResolved(
            requestId: requestId, decision: decision.rawValue, threadId: threadId, turnId: waiting.turnId,
            timestamp: Date.now.formatted(.iso8601)))], projectId: projectId, threadId: threadId)
    }

    func answerQuestion(projectId: String, threadId: String, requestId: String, answers: [String: [String]])
        async throws
    {
        try await takeAction()
        actions.append(.answer(requestId: requestId, answers: answers))
        guard let waiting = waitingTurn(projectId, threadId, requestId) else { throw Self.alreadyAnswered }
        send([.userQuestionResolved(AgentUserQuestionResolved(
            requestId: requestId, answered: true, threadId: threadId, turnId: waiting.turnId,
            timestamp: Date.now.formatted(.iso8601)))], projectId: projectId, threadId: threadId)
    }

    func cancelTurn(projectId: String, threadId: String) async throws {
        try await takeAction()
        actions.append(.cancel(threadId: threadId))
        guard let thread = thread(projectId, threadId), thread.isRunning else { return }
        let turnId = thread.events.last?.turnId
        send([.turnCancelled(AgentTurnCancelled(
            threadId: threadId, turnId: turnId, timestamp: Date.now.formatted(.iso8601)))],
             projectId: projectId, threadId: threadId)
    }

    // MARK: Driving the fake

    /// Stores events as the desktop would and sends them to the thread's subscribers.
    func send(_ events: [AgentTimelineEvent], projectId: String, threadId: String, isCut: Bool = false) {
        guard let index = threads[projectId]?.firstIndex(where: { $0.summary.id == threadId }) else { return }
        threads[projectId]?[index].events += events
        updateRunning(events, projectId: projectId, index: index)
        let batch = RemoteThreadEvents(
            threadId: threadId, events: events.map { RemoteTimelineEntry(event: $0, isCut: isCut ? true : nil) })
        for subscriber in subscribers.values where subscriber.thread == threadId {
            subscriber.continuation.yield(.events(batch))
        }
    }

    /// Stores events without sending them, as while the phone was away.
    func store(_ events: [AgentTimelineEvent], projectId: String, threadId: String) {
        guard let index = threads[projectId]?.firstIndex(where: { $0.summary.id == threadId }) else { return }
        threads[projectId]?[index].events += events
        updateRunning(events, projectId: projectId, index: index)
    }

    /// Whether a turn runs follows the turn's own events, as on the desktop.
    private func updateRunning(_ events: [AgentTimelineEvent], projectId: String, index: Int) {
        for event in events {
            switch event {
            case .turnStarted: threads[projectId]?[index].isRunning = true
            case .turnCompleted, .turnFailed, .turnCancelled: threads[projectId]?[index].isRunning = false
            default: break
            }
        }
    }

    /// Acts as a desktop that started a new session: tells subscribers to resync and subscribes them again.
    func sendResync(projectId: String) {
        for subscriber in subscribers.values {
            subscriber.continuation.yield(.resync)
            sendLatestTurn(projectId: projectId, threadId: subscriber.thread, to: subscriber.continuation)
        }
    }

    func setThreads(_ list: [Thread], projectId: String) {
        threads[projectId] = list
        for watcher in listWatchers.values where watcher.project == projectId {
            watcher.continuation.yield()
        }
    }

    func setMaxPageEvents(_ value: Int) {
        maxPageEvents = value
    }

    func setHistoryError(_ error: (any Error)?) {
        historyError = error
        historyFailuresLeft = nil
    }

    /// The next `count` history requests throw `error`; the ones after them succeed.
    func failNextHistory(_ error: any Error, count: Int = 1) {
        historyError = error
        historyFailuresLeft = count
    }

    /// History requests wait until ``releaseHistory()``, as replies the desktop has yet to send. They are counted in
    /// ``historyRequests`` as they come in.
    func holdHistory() {
        isHoldingHistory = true
    }

    func releaseHistory() {
        isHoldingHistory = false
        let held = heldHistory
        heldHistory = []
        for continuation in held { continuation.resume() }
    }

    func setProviders(_ providers: RemoteAgentProviders) {
        agentProviders = providers
    }

    /// The next action throws `error` instead of running.
    func failNextAction(_ error: any Error) {
        actionError = error
    }

    /// Actions wait until ``releaseActions()``.
    func holdActions() {
        isHoldingActions = true
    }

    func releaseActions() {
        isHoldingActions = false
        let held = heldActions
        heldActions = []
        for continuation in held { continuation.resume() }
    }

    private func takeAction() async throws {
        if isHoldingActions {
            await withCheckedContinuation { heldActions.append($0) }
        }
        if let error = actionError {
            actionError = nil
            throw error
        }
    }

    /// The turn of a permission or question request that still waits for an answer.
    private func waitingTurn(_ projectId: String, _ threadId: String, _ requestId: String) -> Waiting? {
        var turn: Waiting?
        for event in thread(projectId, threadId)?.events ?? [] {
            switch event {
            case .permissionRequested(let requested) where requested.request.requestId == requestId:
                turn = Waiting(turnId: requested.turnId)
            case .userQuestionRequested(let requested) where requested.request.requestId == requestId:
                turn = Waiting(turnId: requested.turnId)
            case .permissionResolved(let resolved) where resolved.requestId == requestId:
                turn = nil
            case .userQuestionResolved(let resolved) where resolved.requestId == requestId:
                turn = nil
            case .turnCompleted, .turnFailed, .turnCancelled:
                turn = nil
            default:
                break
            }
        }
        return turn
    }

    private struct Waiting {
        let turnId: String?
    }

    static let alreadyAnswered = RemoteRPCError(
        code: AgentActionError.alreadyAnswered, message: "The request waits for no answer.")
    private static let noThread = RemoteRPCError(code: -32016, message: "The thread is not in the project.")

    // MARK: Internals

    private func thread(_ projectId: String, _ threadId: String) -> Thread? {
        threads[projectId]?.first { $0.summary.id == threadId }
    }

    /// `threads/subscribe` as the desktop answers it: the latest turn with `replace`, then the answer.
    private func sendLatestTurn(
        projectId: String, threadId: String, to continuation: AsyncStream<AgentThreadUpdate>.Continuation
    ) {
        guard let thread = thread(projectId, threadId) else {
            continuation.yield(.failed("The thread is not in the project."))
            return
        }
        let groups = Self.turnGroups(thread.events)
        let latest = groups.last.map { Array(thread.events[$0.start..<$0.end]) } ?? []
        let turnId = latest.lazy.compactMap(\.turnId).first
        continuation.yield(.events(RemoteThreadEvents(
            threadId: threadId, events: latest.map { RemoteTimelineEntry(event: $0) }, replace: true, turnId: turnId)))
        continuation.yield(.subscribed(RemoteThreadSubscribed(isRunning: thread.isRunning, turnId: turnId)))
    }

    private func removeSubscriber(_ key: UUID) {
        subscribers[key] = nil
    }

    private func removeListWatcher(_ key: UUID) {
        listWatchers[key] = nil
    }

    /// The desktop's `RemoteThreadStreams.TurnGroups`: an event with a turn ID starts a new group when the ID changes;
    /// one without stays with the group before it.
    static func turnGroups(_ events: [AgentTimelineEvent]) -> [(start: Int, end: Int)] {
        var groups: [(Int, Int)] = []
        var start = 0
        var current: String?
        for (index, event) in events.enumerated() {
            guard let turn = event.turnId else { continue }
            if current != nil, turn != current, index > start {
                groups.append((start, index))
                start = index
            }
            current = turn
        }
        if events.count > start { groups.append((start, events.count)) }
        return groups
    }

    /// The desktop's `RemoteThreadStreams.Page`, with a count of events standing in for its byte limit.
    static func page(_ events: [AgentTimelineEvent], before: Int, maxTurns: Int, maxEvents: Int)
        -> ([RemoteTimelineEntry], Int)
    {
        var page: [RemoteTimelineEntry] = []
        var start = before
        var turns = 0
        for group in turnGroups(events).reversed() {
            if group.start >= before { continue }
            if turns == maxTurns { break }
            turns += 1
            for index in stride(from: min(group.end, before) - 1, through: group.start, by: -1) {
                if !page.isEmpty, page.count >= maxEvents { return (page.reversed(), start) }
                page.append(RemoteTimelineEntry(event: events[index]))
                start = index
            }
        }
        return (page.reversed(), start)
    }
}
