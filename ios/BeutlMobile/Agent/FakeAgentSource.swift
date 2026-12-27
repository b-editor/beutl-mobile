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
        case respondSurface(threadId: String, answer: AgentSurfaceAnswer)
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
    /// Frames attached to messages sent, in order.
    private(set) var sentFrames: [RemoteFrameAttachment] = []
    /// Material files attached to messages sent, in order.
    private(set) var sentFiles: [RemoteThreadFileAttachment] = []
    /// The exports started, in order.
    private(set) var startedExports: [RemoteExport] = []
    /// The offers whose download was asked for, in order.
    private(set) var downloadedOffers: [String] = []
    private var nextDownloadError: (any Error)?
    private var isHoldingExports = false
    private var isHoldingDownloads = false
    private var heldDownloads: [CheckedContinuation<Void, Never>] = []
    /// How often `exports/status` was asked.
    private(set) var statusRequests = 0
    private var exports: [String: RemoteExport] = [:]
    private var exportWatchers: [UUID: AsyncStream<RemoteExport>.Continuation] = [:]
    /// The providers `agents/providers` lists.
    var agentProviders: RemoteAgentProviders
    /// When set, the next action throws it instead of running, as a desktop that refuses it.
    var actionError: (any Error)?
    /// When set, an action waits until ``releaseActions()``, as a slow desktop.
    private var isHoldingActions = false
    private var heldActions: [CheckedContinuation<Void, Never>] = []
    private var createdThreads = 0
    private var startedTurns = 0
    /// Tool calls whose completion entry a history page or subscription delivers cut, as the desktop cuts large ones.
    private var cutToolCalls: Set<String> = []
    private var nextToolOutputError: (any Error)?
    private var truncatesToolOutput = false
    private var isHoldingReplies = false
    private var heldReplies: [CheckedContinuation<Void, Never>] = []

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
        // Read now: a page on its way holds what the thread held when it was asked for.
        let events = thread(projectId, threadId)?.events ?? []
        let before = min(max(before ?? events.count, 0), events.count)
        let (entries, start) = Self.page(events, before: before, maxTurns: min(max(maxTurns ?? 10, 1), 50),
                                         maxEvents: maxPageEvents)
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
        return RemoteThreadHistory(events: cutEntries(entries), start: start, hasMore: start > 0)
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
        if let error = nextToolOutputError {
            nextToolOutputError = nil
            throw error
        }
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
        if truncatesToolOutput {
            let shortened = outputs.map { part in
                RemoteToolOutputPart(
                    type: part.type, text: part.text.map { String($0.prefix(20)) },
                    mimeType: part.mimeType, data: nil, uri: part.uri)
            }
            return RemoteToolOutput(outputs: shortened, isComplete: false, input: input)
        }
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
    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?) async throws
        -> RemoteThreadSent
    {
        try await send(projectId: projectId, threadId: threadId, text: text, frame: frame, files: nil)
    }

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?,
              files: [RemoteThreadFileAttachment]?) async throws -> RemoteThreadSent
    {
        try await takeAction()
        guard let thread = thread(projectId, threadId) else { throw Self.noThread }
        actions.append(.send(threadId: threadId, text: text))
        if let frame { sentFrames.append(frame) }
        if let files { sentFiles.append(contentsOf: files) }
        if thread.isRunning { return RemoteThreadSent(isQueued: true) }
        startedTurns += 1
        let turn = FakeTurn(threadId: threadId, turnId: "sent-\(startedTurns)", at: .now)
        turn.user(text)
        send(turn.events, projectId: projectId, threadId: threadId)
        return RemoteThreadSent(turnId: turn.turnId)
    }

    func importMaterial(projectId: String, fileURL: URL, name: String?) async throws -> RemoteMaterial {
        let fileName = name ?? fileURL.lastPathComponent
        let isImage = ["png", "jpg", "jpeg", "heic", "gif", "webp"].contains(fileURL.pathExtension.lowercased())
        return RemoteMaterial(
            id: fileName, name: fileName,
            mediaType: isImage ? "image/jpeg" : "video/mp4",
            path: "/projects/\(projectId)/resources/materials/\(fileName)", isImage: isImage)
    }

    func startExport(projectId: String, scene: String?) async throws -> RemoteExport {
        try await takeAction()
        let id = "export-\(UUID().uuidString)"
        let export = RemoteExport(
            exportId: id, projectId: projectId, scene: scene ?? "Main.scene", state: .completed,
            completedFrames: 30, totalFrames: 30, fileName: "export.mp4", mediaType: "video/mp4", offerId: id,
            message: nil)
        startedExports.append(export)
        guard !isHoldingExports else {
            let running = RemoteExport(
                exportId: id, projectId: projectId, scene: export.scene, state: .running, completedFrames: 0,
                totalFrames: 30)
            exports[id] = running
            return running
        }
        finish(export)
        return export
    }

    private func finish(_ export: RemoteExport, notifies: Bool = true) {
        exports[export.exportId] = export
        guard notifies else { return }
        for continuation in exportWatchers.values { continuation.yield(export) }
    }

    func exportStatus(exportId: String) async throws -> RemoteExport {
        statusRequests += 1
        try await takeAction()
        guard let export = exports[exportId] else {
            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The export is not available.")
        }
        return export
    }

    func cancelExport(exportId: String) async throws -> RemoteExport {
        try await takeAction()
        guard let export = exports[exportId] else {
            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The export is not available.")
        }
        let cancelled = RemoteExport(
            exportId: export.exportId, projectId: export.projectId, scene: export.scene, state: .cancelled,
            completedFrames: export.completedFrames, totalFrames: export.totalFrames, message: "Cancelled")
        exports[exportId] = cancelled
        return cancelled
    }

    func exportChanges() async -> AsyncStream<RemoteExport> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RemoteExport.self)
        exportWatchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeExportWatcher(id) }
        }
        return stream
    }

    private func removeExportWatcher(_ id: UUID) {
        exportWatchers[id] = nil
    }

    func downloadExport(offerId: String, to destination: URL) async throws -> URL {
        downloadedOffers.append(offerId)
        if isHoldingDownloads {
            await withCheckedContinuation { heldDownloads.append($0) }
        }
        if let error = nextDownloadError {
            nextDownloadError = nil
            throw error
        }
        let data = Data("fake exported video".utf8)
        try data.write(to: destination, options: .atomic)
        return destination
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

    /// Records a card response as the desktop does: an optional prompt starts a turn, then the state event reaches
    /// the subscribers so the card shows the choice or answers.
    func respondSurface(projectId: String, threadId: String, answer: AgentSurfaceAnswer) async throws {
        try await takeAction()
        actions.append(.respondSurface(threadId: threadId, answer: answer))
        guard let thread = thread(projectId, threadId) else { throw Self.noThread }

        let isState = answer.optionId != nil || answer.formSkipped == true || answer.formValues != nil
        if !isState, answer.prompt == nil, answer.navigateUri == nil { throw Self.invalidSurfaceAnswer }
        if answer.prompt != nil, answer.navigateUri != nil { throw Self.invalidSurfaceAnswer }

        if let prompt = answer.prompt, !prompt.isEmpty, !thread.isRunning {
            startedTurns += 1
            let turn = FakeTurn(threadId: threadId, turnId: "sent-\(startedTurns)", at: .now)
            turn.user(prompt)
            send(turn.events, projectId: projectId, threadId: threadId)
        }
        if isState {
            let event = AgentUiSurfaceStateChanged(
                surfaceTurnId: answer.surfaceTurnId, toolCallId: answer.toolCallId, surfaceId: answer.surfaceId,
                selectedOptionId: answer.optionId,
                formValues: answer.formSkipped == true ? nil : answer.formValues,
                formSkipped: answer.formSkipped, threadId: threadId, turnId: nil,
                timestamp: Date.now.formatted(.iso8601))
            send([.uiSurfaceStateChanged(event)], projectId: projectId, threadId: threadId)
        }
        if isHoldingReplies {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in heldReplies.append(continuation) }
        }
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

    /// Goes back to before a turn, as the desktop does: the turn and every later one are gone. So are the states of
    /// sessions that ended, which moves the positions of the events after them.
    func rewind(to turnId: String, projectId: String, threadId: String) {
        guard let index = threads[projectId]?.firstIndex(where: { $0.summary.id == threadId }),
              let events = threads[projectId]?[index].events,
              let start = events.firstIndex(where: { $0.turnId == turnId }) else { return }
        let kept = events[..<start].filter {
            if case .sessionStateChanged(let session) = $0 { session.lastEntryId != nil } else { true }
        }
        threads[projectId]?[index].events = kept
        let rewound = RemoteThreadRewound(
            threadId: threadId, rewoundTurnId: turnId, throughTurnId: kept.lazy.compactMap(\.turnId).last)
        for subscriber in subscribers.values where subscriber.thread == threadId {
            subscriber.continuation.yield(.rewound(rewound))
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

    /// Lists a project the desktop has just made, so that it can be opened.
    func addProject(_ project: RemoteProject) {
        projects[project.id] = project
    }

    /// Changes a thread's entry in the list and tells the watchers.
    func updateSummary(projectId: String, threadId: String, _ change: @Sendable (inout RemoteThreadSummary) -> Void) {
        guard var list = threads[projectId], let index = list.firstIndex(where: { $0.summary.id == threadId })
        else { return }
        change(&list[index].summary)
        guard list[index].summary != threads[projectId]?[index].summary else { return }
        setThreads(list, projectId: projectId)
    }

    func isRunning(projectId: String, threadId: String) -> Bool {
        thread(projectId, threadId)?.isRunning ?? false
    }

    /// The turn of the thread's latest event that belongs to one.
    func latestTurnId(projectId: String, threadId: String) -> String? {
        thread(projectId, threadId)?.events.reversed().lazy.compactMap(\.turnId).first
    }

    /// Sends the progress of a held export, or its end. One that has ended, such as by being cancelled, stays as it is.
    func report(_ export: RemoteExport) {
        guard exports[export.exportId]?.state == .running else { return }
        finish(export)
    }

    func setMaxPageEvents(_ value: Int) {
        maxPageEvents = value
    }

    func setHistoryError(_ error: (any Error)?) {
        historyError = error
        historyFailuresLeft = nil
    }

    /// Leaves the given tool calls' outputs out of history pages and subscriptions, with `isCut` set, as the desktop
    /// cuts a large tool output; `threads/toolOutput` still returns the whole call.
    func setCutToolCalls(_ ids: Set<String>) {
        cutToolCalls = ids
    }

    /// The next download of an export throws `error`.
    func failNextDownload(_ error: any Error) {
        nextDownloadError = error
    }

    /// Exports started from now on run until ``finishExports()``.
    func holdExports() {
        isHoldingExports = true
    }

    /// Finishes the exports that run, and tells the watchers unless the notification gets lost.
    func finishExports(notifies: Bool = true) {
        isHoldingExports = false
        for export in startedExports where exports[export.exportId]?.state == .running {
            finish(export, notifies: notifies)
        }
    }

    /// Downloads wait until ``releaseDownloads()``, as a large video does.
    func holdDownloads() {
        isHoldingDownloads = true
    }

    func releaseDownloads() {
        isHoldingDownloads = false
        let held = heldDownloads
        heldDownloads = []
        for continuation in held { continuation.resume() }
    }

    /// Forgets the exports, as a desktop that has restarted.
    func forgetExports() {
        exports = [:]
    }

    /// The next `threads/toolOutput` call throws `error`.
    func failNextToolOutput(_ error: any Error) {
        nextToolOutputError = error
    }

    /// `threads/toolOutput` returns shortened text with `isComplete: false`.
    func truncateToolOutput(_ value: Bool) {
        truncatesToolOutput = value
    }

    /// Surface responses wait after emitting their events, until ``releaseReplies()``, as a slow reply over the relay.
    func holdReplies() {
        isHoldingReplies = true
    }

    func releaseReplies() {
        isHoldingReplies = false
        let held = heldReplies
        heldReplies = []
        for continuation in held { continuation.resume() }
    }

    private func cutEntries(_ entries: [RemoteTimelineEntry]) -> [RemoteTimelineEntry] {
        guard !cutToolCalls.isEmpty else { return entries }
        return entries.map { entry in
            if case .toolCallCompleted(let completed) = entry.event,
               cutToolCalls.contains(completed.toolCallId) {
                return RemoteTimelineEntry(
                    event: .toolCallCompleted(AgentToolCallCompleted(
                        toolCallId: completed.toolCallId, status: completed.status, outputs: nil,
                        parentToolCallId: completed.parentToolCallId, threadId: completed.threadId,
                        turnId: completed.turnId, timestamp: completed.timestamp)),
                    isCut: true)
            }
            return entry
        }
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

    /// Answers the history requests from now on, before the ones that wait.
    func answerNewHistoryFirst() {
        isHoldingHistory = false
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

    var hasHeldActions: Bool { !heldActions.isEmpty }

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
    private static let invalidSurfaceAnswer = RemoteRPCError(
        code: RemoteErrorCodes.invalidParams, message: "The card response is empty.")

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
            threadId: threadId, events: cutEntries(latest.map { RemoteTimelineEntry(event: $0) }),
            replace: true, turnId: turnId)))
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
