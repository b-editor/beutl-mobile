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
    /// What the composer holds.
    var draft = ""
    /// A preview frame attached to the message the composer sends, until it is sent or removed.
    var frame: RemoteFrameAttachment?
    /// A photo or video imported into the project's materials, attached to the composer's next message.
    var material: RemoteMaterial?
    /// A picked photo or video is uploading and being imported on the desktop.
    private(set) var isUploadingMaterial = false
    /// A message is on its way to the desktop.
    private(set) var isSending = false
    /// A Stop is on its way to the desktop.
    private(set) var isStopping = false
    /// The permission or question whose answer is on its way to the desktop.
    private(set) var respondingRequestId: String?
    /// Requests this phone answered, or found answered elsewhere, before their resolved event came.
    private(set) var answeredRequestIds: Set<String> = []
    /// Messages the desktop queued behind the running turn, which start one per turn.
    private(set) var queuedMessages = 0
    /// Why the last action failed, such as a project the desktop has not loaded or a busy thread, until dismissed.
    var actionError: String?
    /// Generative UI cards whose cut `present_ui` output the phone fetched, by card state key.
    @ObservationIgnored private var surfaceFetches: [String: AgentSurfaceFetchResult] = [:]
    /// Card keys whose cut output fetch failed or is still under way, so the timeline can show a retry or loading row.
    @ObservationIgnored private var surfaceFetchErrors: Set<String> = []
    /// Counts state events received per card, so a late response does not override a newer desktop choice.
    @ObservationIgnored private var surfaceStateVersions: [String: Int] = [:]
    /// Choices and form results this phone sent, shown before their state events arrive.
    @ObservationIgnored private var localSurfaceStates: [String: AgentSurfaceLocalState] = [:]
    /// Cards with a response on its way to the desktop.
    private(set) var respondingSurfaceKeys: Set<String> = []

    /// Turns the subscription replaced or added to since it (last) started, or the desktop last went back: newer than
    /// any page of history.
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

    /// The permissions the turn waits on, less those answered and not yet resolved.
    var pendingPermissions: [AgentPermissionRequest] {
        timeline.pendingPermissions.filter { !answeredRequestIds.contains($0.requestId) }
    }

    /// The question the turn waits on, unless it was answered and not yet resolved.
    var pendingQuestion: AgentQuestionRequest? {
        timeline.pendingQuestion.flatMap { answeredRequestIds.contains($0.requestId) ? nil : $0 }
    }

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
                case .turnStarted:
                    isRunning = true
                    queuedMessages = max(queuedMessages - 1, 0)
                case .turnCompleted, .turnFailed, .turnCancelled: isRunning = false
                case .uiSurfaceStateChanged(let state):
                    let key = AgentSurfaceCard.key(
                        turnId: state.surfaceTurnId, toolCallId: state.toolCallId)
                    localSurfaceStates[key] = nil
                    surfaceStateVersions[key, default: 0] += 1
                default: break
                }
            }
            refresh()
        case .rewound(let rewound):
            transcript.rewind(to: rewound.rewoundTurnId)
            // The desktop goes back only between turns, so every turn left is stored whole.
            live = []
            // What it kept can be older than everything that was held.
            if transcript.turns.isEmpty, rewound.throughTurnId != nil { loadState = .loading }
            refresh()
            startResync()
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

    /// Loads the page before the first turn held, when the conversation is scrolled to its top. A page that adds
    /// nothing, as one holding only the start of a long turn already held whole, is followed by the page before it,
    /// so a tap always shows something earlier while there is some. A page that fails says so in ``actionError``.
    func loadEarlier() async {
        guard transcript.hasEarlier, transcript.historyStart != nil, !isLoadingEarlier else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        let generation = generation
        for _ in 0..<maxResyncPages {
            guard transcript.hasEarlier, let start = transcript.historyStart else { return }
            let page: RemoteThreadHistory
            do {
                page = try await source.history(projectId: projectId, threadId: threadId, before: start, maxTurns: nil)
            } catch is CancellationError {
                return
            } catch {
                guard generation == self.generation else { return }
                actionError = String(localized: "Earlier activity could not be loaded. \(AgentActionError.message(error))")
                return
            }
            // A resync replaced the held turns meanwhile; its pages are newer than this one.
            guard generation == self.generation, transcript.historyStart == start else { return }
            let added = transcript.prepend(page)
            refresh()
            if added { return }
        }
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

    /// Fetches a cut `present_ui` output so its card can be drawn. The card row shows a loading placeholder while
    /// this runs and a retry when it fails.
    func loadSurface(_ card: AgentSurfaceCard) async {
        let key = card.stateKey
        guard surfaceFetches[key] == nil else { return }
        surfaceFetchErrors.remove(key)
        do {
            let output = try await source.toolOutput(
                projectId: projectId, threadId: threadId, toolCallId: card.toolCallId)
            guard surfaceFetches[key] == nil else { return }
            let (surface, hasPayload) = AgentUiSurface.decodeToolOutput(output)
            if let surface {
                surfaceFetches[key] = .surface(surface)
            } else if hasPayload || !output.isComplete {
                // An incomplete output can stop inside the JSON; keep the unavailable row instead of dropping it.
                surfaceFetches[key] = .unavailable
            } else {
                surfaceFetches[key] = .noPayload
            }
            refresh()
        } catch is CancellationError {
        } catch {
            surfaceFetchErrors.insert(key)
            refresh()
        }
    }

    func retrySurface(_ card: AgentSurfaceCard) async {
        let key = card.stateKey
        surfaceFetchErrors.remove(key)
        refresh()
        await loadSurface(card)
    }

    func isResponding(to card: AgentSurfaceCard) -> Bool {
        respondingSurfaceKeys.contains(card.stateKey)
    }

    // MARK: Acting (`threads.write`)

    /// Sends the draft. The draft is kept when the desktop refuses it, so nothing typed is lost. Returns whether the
    /// desktop took the message.
    @discardableResult
    func send() async -> Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isUploadingMaterial else {
            actionError = String(localized: "Wait for the photo or video to finish importing before sending.")
            return false
        }
        guard !text.isEmpty, !isSending else { return false }
        isSending = true
        defer { isSending = false }
        let frame = frame
        let material = material
        let files = material.map {
            [RemoteThreadFileAttachment(path: $0.path, name: $0.name, mediaType: $0.mediaType)]
        }
        do {
            let sent = try await source.send(
                projectId: projectId, threadId: threadId, text: text, frame: frame, files: files)
            actionError = nil
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            if self.frame == frame { self.frame = nil }
            if self.material == material { self.material = nil }
            if sent.isQueued == true { queuedMessages += 1 }
            return true
        } catch {
            actionError = AgentActionError.message(error)
            return false
        }
    }

    /// Uploads a picked photo or video and imports it into the project's resources as a material.
    func attachMedia(fileURL: URL, name: String? = nil) async {
        guard !isUploadingMaterial else { return }
        isUploadingMaterial = true
        material = nil
        defer { isUploadingMaterial = false }
        do {
            material = try await source.importMaterial(projectId: projectId, fileURL: fileURL, name: name)
            actionError = nil
        } catch is CancellationError {
        } catch {
            actionError = String(localized: "The photo or video could not be sent. \(AgentActionError.message(error))")
        }
    }

    /// Stops the running turn.
    func stop() async {
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        do {
            try await source.cancelTurn(projectId: projectId, threadId: threadId)
            actionError = nil
        } catch {
            actionError = AgentActionError.message(error)
        }
    }

    func resolvePermission(_ request: AgentPermissionRequest, decision: String) async {
        guard let decision = RemotePermissionDecision(rawValue: decision) else { return }
        await respond(to: request.requestId) {
            try await self.source.respondPermission(
                projectId: self.projectId, threadId: self.threadId, requestId: request.requestId, decision: decision)
        }
    }

    func answer(_ request: AgentQuestionRequest, answers: [String: [String]]) async {
        await respond(to: request.requestId) {
            try await self.source.answerQuestion(
                projectId: self.projectId, threadId: self.threadId, requestId: request.requestId, answers: answers)
        }
    }

    // MARK: Generative UI cards (`threads.surface`)

    /// Applies an option of an `optionGallery` card: runs its action (sending its prompt or opening its link) and
    /// records the choice in one call. Without its own action, the option sends its title and id to the agent.
    @discardableResult
    func applySurfaceOption(_ card: AgentSurfaceCard, option: AgentUiOption, surfaceTitle: String) async -> Bool {
        switch option.action {
        case .sendPrompt(_, let prompt, _):
            return await performSurfaceResponse(card, optionId: option.id, prompt: prompt)
        case .navigate(_, let uri, _):
            return await performSurfaceResponse(card, optionId: option.id, navigateUri: uri)
        case .copy:
            return await performSurfaceResponse(card, optionId: option.id)
        case nil:
            return await performSurfaceResponse(
                card, optionId: option.id,
                prompt: AgentUiFormAnswers.optionPrompt(option: option, surfaceTitle: surfaceTitle))
        }
    }

    /// Submits a form card: records the answers and sends the agent its summary and JSON block.
    @discardableResult
    func submitSurfaceForm(_ card: AgentSurfaceCard, values: [String: JSONValue], prompt: String) async -> Bool {
        await performSurfaceResponse(
            card, formValues: .object(values), formSkipped: nil, prompt: prompt)
    }

    /// Skips a form card: records that it was skipped and sends the agent the short note.
    @discardableResult
    func skipSurfaceForm(_ card: AgentSurfaceCard, prompt: String) async -> Bool {
        await performSurfaceResponse(card, formSkipped: true, prompt: prompt)
    }

    /// Runs a card's or list row's action: sends its prompt to the agent or opens its link on the desktop, without
    /// changing the card's state. Copy actions are handled on the phone itself.
    @discardableResult
    func runSurfaceAction(_ card: AgentSurfaceCard, action: AgentUiAction) async -> Bool {
        switch action {
        case .sendPrompt(_, let prompt, _):
            return await performSurfaceResponse(card, prompt: prompt)
        case .navigate(_, let uri, _):
            return await performSurfaceResponse(card, navigateUri: uri)
        case .copy:
            return false
        }
    }

    private func performSurfaceResponse(
        _ card: AgentSurfaceCard, optionId: String? = nil, formValues: JSONValue? = nil,
        formSkipped: Bool? = nil, prompt: String? = nil, navigateUri: String? = nil
    ) async -> Bool {
        guard let surfaceId = card.surface?.surfaceId ?? card.surfaceId, !respondingSurfaceKeys.contains(card.stateKey)
        else { return false }
        let hasState = optionId != nil || formValues != nil || formSkipped == true
        let answer = AgentSurfaceAnswer(
            toolCallId: card.toolCallId, surfaceId: surfaceId, surfaceTurnId: card.turnId, optionId: optionId,
            formValues: formSkipped == true ? nil : formValues, formSkipped: formSkipped, prompt: prompt,
            navigateUri: navigateUri)
        let stateVersion = surfaceStateVersions[card.stateKey, default: 0]
        respondingSurfaceKeys.insert(card.stateKey)
        defer { respondingSurfaceKeys.remove(card.stateKey) }
        do {
            try await source.respondSurface(projectId: projectId, threadId: threadId, answer: answer)
            actionError = nil
            if hasState, surfaceStateVersions[card.stateKey, default: 0] == stateVersion {
                var state = localSurfaceStates[card.stateKey] ?? AgentSurfaceLocalState()
                if let optionId { state.choose(optionId) }
                if state.formResult == nil, formSkipped == true || formValues != nil {
                    let skipped = formSkipped == true
                    state.formResult = AgentUiFormResult(
                        isSkipped: skipped, values: skipped ? nil : formValues)
                }
                localSurfaceStates[card.stateKey] = state
                refresh()
            }
            return true
        } catch {
            actionError = AgentActionError.message(error)
            return false
        }
    }

    /// Answers a request once. The card goes as soon as the desktop takes the answer, before its resolved event; a
    /// request answered elsewhere first (`-32018`) goes quietly, and its resolved event says how it was answered.
    private func respond(to requestId: String, _ action: @escaping () async throws -> Void) async {
        guard respondingRequestId == nil, !answeredRequestIds.contains(requestId) else { return }
        respondingRequestId = requestId
        defer { respondingRequestId = nil }
        do {
            try await action()
            actionError = nil
            answeredRequestIds.insert(requestId)
        } catch where AgentActionError.isAlreadyAnswered(error) {
            answeredRequestIds.insert(requestId)
        } catch {
            actionError = AgentActionError.message(error)
        }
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

    /// After `resumed: false` or a rewind: reads pages from the newest back until one reaches a turn already held (past
    /// the page's first turn, which may be cut), then replaces the turns they hold. After a rewind they replace all the
    /// turns held, so they go back to the first of them.
    private func startResync() {
        generation += 1
        let generation = generation
        resyncTask?.cancel()
        resyncTask = Task { await self.resync(generation: generation) }
    }

    private func resync(generation: Int) async {
        let older = transcript.turns.compactMap(\.turnId).filter { !live.contains($0) }
        let held = Set(transcript.hasHistory ? older : Array(older.prefix(1)))
        var failure: (any Error)?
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
                    if held.isEmpty || reachesHeld || !page.hasMore { break }
                    before = page.start
                }
            } catch is CancellationError {
                return
            } catch {
                failure = error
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
        // Nothing is on the screen, as after a rewind past every turn that was held.
        if loadState == .loading, let failure {
            loadState = .failed(AgentActionError.message(failure))
            return
        }
        liveError = String(localized: "Some earlier activity could not be loaded.")
        canRetryCatchUp = true
    }

    private func refresh() {
        timeline = AgentTimeline.build(
            transcript.turns, isRunning: isRunning, surfaceCache: surfaceFetches,
            surfaceErrors: surfaceFetchErrors, localStates: localSurfaceStates)
        // Forget answers whose requests the timeline no longer holds.
        let waiting = Set(timeline.pendingPermissions.map(\.requestId) + [timeline.pendingQuestion?.requestId].compactMap(\.self))
        answeredRequestIds.formIntersection(waiting)
        if !transcript.turns.isEmpty { loadState = .loaded }
    }
}
