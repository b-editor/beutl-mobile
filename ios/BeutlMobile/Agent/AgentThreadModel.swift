import Foundation
import Observation

/// The state behind a thread's conversation: its history, the live events after it, and what the agent is doing.
@MainActor
@Observable
final class AgentThreadModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let projectId: String
    let threadId: String
    @ObservationIgnored private let source: any AgentSource
    /// How many pages a resync reads at most while looking for a turn it holds.
    @ObservationIgnored private let maxResyncPages: Int
    /// How long a failed catch-up waits before its first retry; later retries wait longer.
    @ObservationIgnored private let resyncRetryDelay: Duration

    private(set) var transcript = AgentTranscript()
    /// The conversation's rows, the live status and the requests waiting, from ``transcript``.
    private(set) var timeline = AgentTimeline()
    private(set) var loadState: LoadState = .loading
    /// The subscription's word on whether a turn runs, kept up to date by the turn's own events.
    private(set) var isRunning = false
    /// Whole inputs and outputs of tool calls (`threads/toolOutput`), fetched when a cut one is opened.
    private(set) var toolOutputs: [String: RemoteToolOutput] = [:]
    private(set) var isLoadingEarlier = false
    /// What the composer holds. Sending waits for b-editor/beutl#5540.
    var draft = ""

    /// Turns the subscription replaced or added to since it (last) started: newer than any page of history.
    @ObservationIgnored private var live: Set<String> = []
    /// Bumps on each resync, so an older one's pages are dropped.
    @ObservationIgnored private var generation = 0
    /// The resync under way, cancelled by the next one and when the thread is left.
    @ObservationIgnored private var resyncTask: Task<Void, Never>?
    /// Why live updates stopped while the history stays on screen, such as a thread the desktop no longer has.
    private(set) var liveError: String?
    /// Whether ``liveError`` says a catch-up failed every try, which ``retryCatchUp()`` can start again.
    private(set) var canRetryCatchUp = false

    init(projectId: String, threadId: String, source: any AgentSource, maxResyncPages: Int = 20,
         resyncRetryDelay: Duration = .seconds(2)) {
        self.projectId = projectId
        self.threadId = threadId
        self.source = source
        self.maxResyncPages = maxResyncPages
        self.resyncRetryDelay = resyncRetryDelay
    }

    /// Whether the phone can send, answer and stop here. False until b-editor/beutl#5540.
    var canAct: Bool { source.commands.isAvailable }

    var hasEarlier: Bool { transcript.hasEarlier }

    /// Subscribes, loads the newest history and applies live events until the task is cancelled (which
    /// unsubscribes).
    func run() async {
        // A model kept from an earlier visit starts its subscription afresh: turns it marked live then are history now.
        live = []
        liveError = nil
        canRetryCatchUp = false
        generation += 1
        let updates = await source.subscribe(projectId: projectId, threadId: threadId)
        let history = Task { await self.loadNewest(generation: self.generation) }
        defer {
            history.cancel()
            resyncTask?.cancel()
        }
        for await update in updates {
            handle(update)
        }
    }

    /// Applies one update from the subscription.
    func handle(_ update: AgentThreadUpdate) {
        switch update {
        case .subscribed(let result):
            liveError = nil
            canRetryCatchUp = false
            isRunning = result.isRunning
            refresh()
        case .events(let batch):
            live.formUnion(transcript.apply(batch))
            for entry in batch.events {
                switch entry.event {
                case .turnStarted: isRunning = true
                case .turnCompleted, .turnFailed, .turnCancelled: isRunning = false
                default: break
                }
            }
            refresh()
        case .resync:
            live = []
            startResync()
        case .failed(let message):
            if transcript.turns.isEmpty {
                loadState = .failed(message)
            } else {
                liveError = message
                canRetryCatchUp = false
            }
        }
    }

    /// Starts again a catch-up that failed every try, keeping the turns the subscription brought since.
    func retryCatchUp() {
        guard canRetryCatchUp else { return }
        liveError = nil
        canRetryCatchUp = false
        startResync()
    }

    /// Loads the page before the first turn held, when the conversation is scrolled to its top.
    func loadEarlier() async {
        guard transcript.hasEarlier, let start = transcript.historyStart, !isLoadingEarlier else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        let generation = generation
        guard let page = try? await source.history(projectId: projectId, threadId: threadId, before: start, maxTurns: nil),
              generation == self.generation, transcript.historyStart == start else { return }
        transcript.prepend(page)
        refresh()
    }

    /// Loads the newest page again, as after an error.
    func retry() async {
        loadState = .loading
        await loadNewest(generation: generation)
    }

    /// `threads/toolOutput`: a tool call's whole input and outputs. Kept only for a call that has finished, as a
    /// running one's outputs are still to come.
    func toolOutput(_ toolCallId: String, isFinished: Bool = true) async throws -> RemoteToolOutput {
        if let held = toolOutputs[toolCallId] { return held }
        let output = try await source.toolOutput(projectId: projectId, threadId: threadId, toolCallId: toolCallId)
        if isFinished { toolOutputs[toolCallId] = output }
        return output
    }

    // MARK: Commands (b-editor/beutl#5540)

    func send() async throws {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        try await source.commands.send(projectId: projectId, threadId: threadId, text: text)
        draft = ""
    }

    func resolvePermission(_ request: AgentPermissionRequest, decision: String) async throws {
        try await source.commands.resolvePermission(
            projectId: projectId, threadId: threadId, requestId: request.requestId, decision: decision)
    }

    func answer(_ request: AgentQuestionRequest, answers: [String: [String]]) async throws {
        try await source.commands.answer(
            projectId: projectId, threadId: threadId, requestId: request.requestId, answers: answers)
    }

    func stop() async throws {
        try await source.commands.stop(projectId: projectId, threadId: threadId)
    }

    // MARK: Loading

    private func loadNewest(generation: Int) async {
        do {
            let page = try await source.history(projectId: projectId, threadId: threadId, before: nil, maxTurns: nil)
            guard generation == self.generation else { return }
            transcript.merge(newest: [page], live: live)
            loadState = .loaded
            refresh()
        } catch is CancellationError {
        } catch {
            if transcript.turns.isEmpty { loadState = .failed(error.localizedDescription) }
        }
    }

    /// After `resumed: false`: reads pages from the newest back until one reaches a turn already held (past the
    /// page's first turn, which may be cut), then replaces the turns they hold.
    private func startResync() {
        generation += 1
        let generation = generation
        resyncTask?.cancel()
        resyncTask = Task { await self.resync(generation: generation) }
    }

    private func resync(generation: Int) async {
        let held = Set(transcript.turns.compactMap(\.turnId))
        for attempt in 0..<3 {
            if attempt > 0 {
                // A failed catch-up is tried again; the turns held stay on screen meanwhile.
                try? await Task.sleep(for: resyncRetryDelay * attempt)
            }
            guard generation == self.generation, !Task.isCancelled else { return }
            var pages: [RemoteThreadHistory] = []
            var before: Int?
            do {
                while pages.count < maxResyncPages {
                    let page = try await source.history(
                        projectId: projectId, threadId: threadId, before: before, maxTurns: nil)
                    guard generation == self.generation else { return }
                    pages.insert(page, at: 0)
                    // The same rule the merge anchors on: a held turn the new subscription has not replaced.
                    let turns = AgentTranscript.group(pages.flatMap(\.events))
                    let reachesHeld = turns.dropFirst().contains {
                        $0.turnId.map { held.contains($0) && !live.contains($0) } ?? false
                    }
                    if reachesHeld || !page.hasMore { break }
                    before = page.start
                }
            } catch is CancellationError {
                return
            } catch {
                continue
            }
            guard generation == self.generation else { return }
            transcript.merge(newest: pages, live: live)
            loadState = .loaded
            if canRetryCatchUp {
                liveError = nil
                canRetryCatchUp = false
            }
            refresh()
            return
        }
        guard generation == self.generation else { return }
        liveError = String(localized: "Some earlier activity could not be loaded.")
        canRetryCatchUp = true
    }

    private func refresh() {
        timeline = AgentTimeline.build(transcript.turns, isRunning: isRunning)
        if !transcript.turns.isEmpty { loadState = .loaded }
    }
}
