import Foundation
import Testing
@testable import BeutlMobile

@MainActor
struct AgentThreadModelTests {
    private static let project = "p"
    private static let thread = "th"
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func turn(_ id: String, minute: Double = 0) -> FakeTurn {
        FakeTurn(threadId: thread, turnId: id, at: start.addingTimeInterval(minute * 60))
    }

    private static func summary() -> RemoteThreadSummary {
        RemoteThreadSummary(
            id: thread, title: "T", provider: "claude", isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: start.formatted(.iso8601))
    }

    private func source(_ events: [AgentTimelineEvent], running: Bool = false) -> FakeAgentSource {
        FakeAgentSource(threads: [Self.project: [
            FakeAgentSource.Thread(summary: Self.summary(), events: events, isRunning: running),
        ]])
    }

    /// Runs the model until `condition` holds, then leaves it running in the returned task.
    private func start(_ model: AgentThreadModel, until condition: @escaping @MainActor () -> Bool) async -> Task<Void, Never> {
        let task = Task { await model.run() }
        await waitUntil(condition)
        return task
    }

    /// Polls until `condition` holds, giving up after ``pollBudget`` polls: a stalled runner costs one poll each time.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<pollBudget where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    private func waitForRequests(_ source: FakeAgentSource, _ count: Int) async {
        for _ in 0..<pollBudget where await source.historyRequests.count < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await source.historyRequests.count >= count)
    }

    /// The rows as short strings, a turn's work in brackets.
    private func texts(_ model: AgentThreadModel) -> [String] {
        model.timeline.rows.map { row in
            switch row {
            case .user(let message): "user:\(message.text)"
            case .reply(let reply): "reply:\(reply.text)"
            case .divider(let divider): "divider:\(divider.text)"
            case .work(let section):
                "\(section.isRunning ? "working" : "worked")[\(section.entries.map(Self.text).joined(separator: ", "))]"
            case .surface(let card):
                "surface:\(card.surface?.title ?? card.surfaceId ?? card.toolCallId)"
            }
        }
    }

    private static func text(_ entry: AgentEntry) -> String {
        switch entry {
        case .message(let reply): "agent:\(reply.text)"
        case .reasoning(let thought): "thought:\(thought.text)"
        case .tool(let call): "tool:\(call.name):\(call.status.rawValue)"
        case .toolGroup(let group): "group:\(group.label)"
        case .plan(let plan): "plan:\(plan.progress)"
        case .resolution(let resolution): "resolution:\(resolution.text)"
        case .notice(let notice): "notice:\(notice.text)"
        case .history(let history): "history:\(history.count)"
        }
    }

    private static func turns(_ count: Int) -> [AgentTimelineEvent] {
        (1...count).flatMap { index in
            Self.turn("t\(index)", minute: Double(index)).user("q\(index)").message("a\(index)").completed().events
        }
    }

    // MARK: History paging

    @Test func loadsTheNewestPageThenEarlierOnes() async {
        let source = source(Self.turns(12))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        // Ten turns to a page by default.
        #expect(model.transcript.turns.map(\.id) == (3...12).map { "t\($0)" })
        #expect(model.hasEarlier)

        await model.loadEarlier()
        #expect(model.transcript.turns.map(\.id) == (1...12).map { "t\($0)" })
        #expect(!model.hasEarlier)
        // Each turn: the message, its work (empty, so left out) and its reply.
        #expect(texts(model).prefix(4) == ["user:q1", "reply:a1", "user:q2", "reply:a2"])
        let requests = await source.historyRequests
        #expect(requests.map(\.before) == [nil, model.transcript.historyStart == 0 ? 8 : -1])
    }

    @Test func joinsATurnSplitAcrossPages() async {
        let long = Self.turn("t2", minute: 2).user("long")
        for index in 0..<6 { long.toolStarted("c\(index)", "tool\(index)").toolCompleted("c\(index)", output: "ok") }
        long.message("done").completed()
        let source = source(Self.turn("t1").user("first").message("one").completed().events + long.events)
        // The newest page cannot hold the whole long turn, so it starts inside it.
        await source.setMaxPageEvents(10)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        #expect(model.transcript.turns.count == 1)
        #expect(model.hasEarlier)

        while model.hasEarlier { await model.loadEarlier() }
        #expect(model.transcript.turns.map(\.id) == ["t1", "t2"])
        #expect(model.transcript.turns[1].events.count == long.events.count)
        // The six finished calls fold into one group in the long turn's work.
        #expect(texts(model) == ["user:first", "reply:one", "user:long", "worked[group:Ran 6 tools]", "reply:done"])
    }

    /// The latest turn as the long one of ``joinsATurnSplitAcrossPages()``, with a short turn before it.
    private static func longLatestTurn() -> (first: FakeTurn, long: FakeTurn) {
        let first = Self.turn("t1").user("first").message("one").completed()
        let long = Self.turn("t2", minute: 2).user("long")
        for index in 0..<6 { long.toolStarted("c\(index)", "tool\(index)").toolCompleted("c\(index)", output: "ok") }
        long.message("done").completed()
        return (first, long)
    }

    @Test func loadingEarlierGoesPastPagesThatHoldOnlyAWholeTurnsStart() async {
        // The subscription holds the long latest turn whole, and the desktop's pages are too small for it (as its
        // byte limit makes them for a turn of many tool calls): the pages before the newest hold only its start.
        let (first, long) = Self.longLatestTurn()
        let source = source(first.events + long.events)
        await source.setMaxPageEvents(6)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory && model.transcript.wholeTurns.contains("t2") }
        defer { task.cancel() }
        #expect(model.transcript.turns.map(\.id) == ["t2"])

        // One tap shows the turn before it.
        await model.loadEarlier()
        #expect(model.transcript.turns.map(\.id) == ["t1", "t2"])
        #expect(model.transcript.turns.last?.events.count == long.events.count)
        #expect(texts(model).prefix(2) == ["reply:one", "user:long"])
        #expect(model.actionError == nil)
        #expect(!model.isLoadingEarlier)
    }

    @Test func aPageThatFailsToLoadSaysSo() async {
        let source = source(Self.turns(12))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        await source.failNextHistory(RemoteRPCError(code: RemoteErrorCodes.internalError, message: "Disk error."))
        await model.loadEarlier()
        #expect(model.actionError?.contains("Disk error.") == true)
        #expect(model.transcript.turns.map(\.id) == (3...12).map { "t\($0)" })
        #expect(model.hasEarlier)

        // Another tap loads it.
        model.actionError = nil
        await model.loadEarlier()
        #expect(model.transcript.turns.map(\.id) == (1...12).map { "t\($0)" })
        #expect(model.actionError == nil)
    }

    @Test func aTurnWhoseStartIsNotHeldFoldsItsWork() async {
        let (first, long) = Self.longLatestTurn()
        let last = Self.turn("t3", minute: 4).user("q3").message("a3").completed()
        let source = source(first.events + long.events + last.events)
        // The newest page holds the last turn and the end of the long one.
        await source.setMaxPageEvents(last.events.count + 9)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory && model.transcript.wholeTurns.contains("t3") }
        defer { task.cancel() }
        #expect(model.transcript.turns.map(\.id) == ["t2", "t3"])
        #expect(model.transcript.turns[0].events.first.map { if case .userMessage = $0.event { true } else { false } } == false)

        // The long turn's held work is one finished section, then its reply.
        #expect(texts(model) == ["worked[group:Ran 3 tools]", "reply:done", "user:q3", "reply:a3"])
        #expect(model.timeline.rows.first?.id == "work/t2")
        #expect(!model.timeline.rows.contains { $0.id.hasPrefix("loose/") })

        // With its start in, the whole turn is the same one section.
        while model.hasEarlier { await model.loadEarlier() }
        #expect(texts(model) == [
            "user:first", "reply:one", "user:long", "worked[group:Ran 6 tools]", "reply:done", "user:q3", "reply:a3",
        ])
        #expect(model.timeline.rows.filter { $0.id.hasPrefix("work/t2") }.map(\.id) == ["work/t2"])
    }

    @Test func aTurnCutAfterItsUserMessageFoldsItsWork() async {
        let (first, long) = Self.longLatestTurn()
        let last = Self.turn("t3", minute: 4).user("q3").message("a3").completed()
        let source = source(first.events + long.events + last.events)
        // The newest page starts at the long turn's turnStarted, just after its user message.
        await source.setMaxPageEvents(last.events.count + long.events.count - 1)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory && model.transcript.wholeTurns.contains("t3") }
        defer { task.cancel() }
        #expect(model.transcript.turns.first?.events.first.map { if case .turnStarted = $0.event { true } else { false } } == true)

        #expect(texts(model) == ["worked[group:Ran 6 tools]", "reply:done", "user:q3", "reply:a3"])
        #expect(!model.timeline.rows.contains { $0.id.hasPrefix("loose/") })
    }

    // MARK: Live events

    @Test func mergesTextDeltasIntoTheMessageBeingWritten() async {
        let running = Self.turn("t1").user("go")
        let source = source(running.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory && model.isRunning }
        defer { task.cancel() }

        let live = Self.turn("t1", minute: 1)
        live.delta("Hel", message: "m1").delta("lo ", message: "m1").reasoning("hm").delta("**world**")
        await source.send(live.events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { self.texts(model).last?.contains("world") == true }
        // Deltas with a message ID join it; a delta without one starts another message. While the turn runs,
        // everything stays in its work.
        #expect(texts(model) == ["user:go", "working[agent:Hello , thought:hm, agent:**world**]"])

        // The completed message replaces what its deltas built.
        let done = Self.turn("t1", minute: 2)
        done.message("Hello there", id: "m1").completed()
        await source.send(done.events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { !model.isRunning }
        // The completed message replaces its deltas; the turn's last message becomes its reply, after the work.
        // The message completed last is the reply.
        #expect(texts(model) == ["user:go", "worked[thought:hm, agent:**world**]", "reply:Hello there"])
        #expect(model.timeline.liveStatus == nil)
    }

    @Test func liveEventsOfANewTurnFollowTheHistory() async {
        let source = source(Self.turns(2))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        await source.send(Self.turn("t3", minute: 9).user("next").events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.transcript.turns.count == 3 }
        #expect(model.transcript.turns.map(\.id) == ["t1", "t2", "t3"])
        #expect(model.isRunning)
        #expect(texts(model).suffix(2) == ["user:next", "working[]"])
        guard case .thinking? = model.timeline.liveStatus else { Issue.record("no live status"); return }
    }

    // MARK: Tool rows and cards

    @Test func buildsOneRowPerToolCall() async {
        let turn = Self.turn("t1").user("go")
        turn.toolStarted("c1", "mcp__beutl__apply_edit").toolUpdated("c1", "Moving clips")
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.timeline.rows.count == 2 }
        defer { task.cancel() }

        #expect(texts(model) == ["user:go", "working[tool:apply_edit:running]"])
        guard case .work(let section) = model.timeline.rows[1], case .tool(let running) = section.entries.first else {
            Issue.record("not a tool row")
            return
        }
        #expect(running.heading == "Running apply_edit…")
        #expect(running.serverName == "beutl")
        #expect(running.activitySummary == "Moving clips")
        // The running call's row says what the live status would.
        #expect(model.timeline.liveStatus == nil)

        let done = Self.turn("t1", minute: 1)
        done.toolCompleted("c1", output: "Moved 3 clips\nand more", status: "completed")
            .toolStarted("c2", "mcp__beutl__get_scene").toolCompleted("c2", output: "ok", status: "failed")
            .completed()
        await source.send(done.events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { !model.isRunning }
        #expect(texts(model) == ["user:go", "worked[group:Ran 2 tools]"])
        guard case .work(let ended) = model.timeline.rows[1], case .toolGroup(let group) = ended.entries.first,
              case .tool(let completed) = group.entries.first
        else {
            Issue.record("not a group")
            return
        }
        #expect(group.hasFailure)
        #expect(completed.activitySummary == "Moved 3 clips")
        #expect(completed.output == "Moved 3 clips\nand more")

        let output = try? await model.toolOutput("c1")
        #expect(output?.outputs.first?.text == "Moved 3 clips\nand more")
    }

    @Test func showsPermissionAndQuestionCardsUntilResolved() async {
        let turn = Self.turn("t1").user("go")
        turn.plan([("a", "completed"), ("b", "inProgress")])
            .permission("r1", tool: "mcp__beutl__export_frame")
            .question("r2", "Which?", options: ["A", "B"])
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { !model.timeline.pendingPermissions.isEmpty }
        defer { task.cancel() }

        // Waiting requests take the composer's place; the work shows only the plan.
        #expect(texts(model) == ["user:go", "working[plan:1/2]"])
        let permission = model.timeline.pendingPermissions[0]
        #expect(permission.question == "Allow “export_frame” to run?")
        #expect(permission.choices.map(\.label) == ["Yes", "Yes, and don’t ask again for this session", "No"])
        #expect(permission.choices[1].detail == "beutl")
        #expect(model.timeline.pendingQuestion?.questions.first?.options.map(\.label) == ["A", "B"])

        let resolved = Self.turn("t1", minute: 1)
        resolved.permissionResolved("r1", decision: "allowOnce").questionResolved("r2", answered: false)
            .plan([("a", "completed"), ("b", "completed")])
        await source.send(resolved.events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.timeline.pendingQuestion == nil }
        // Once answered, a line in the work says how.
        #expect(texts(model) == [
            "user:go",
            "working[plan:2/2, resolution:Allow once · export_frame, resolution:Request closed]",
        ])
        #expect(model.timeline.pendingPermissions.isEmpty)
    }

    @Test func choicesFollowTheDecisionsTheAgentSupports() {
        let choices = AgentPermissionRequest.choices(supported: ["allowOnce", "rejectAlways"], serverName: nil)
        #expect(choices.map(\.decision) == ["allowOnce", "rejectAlways"])
        #expect(choices.map(\.label) == ["Yes", "Always reject"])
    }

    @Test func endsATurnThatStoppedWithoutSaying() {
        let turn = Self.turn("t1").user("go").toolStarted("c1", "Bash").permission("r1", tool: "Bash")
        let entries = turn.events.map { RemoteTimelineEntry(event: $0) }
        let timeline = AgentTimeline.build([AgentTurn(turnId: "t1", events: entries)], isRunning: false)
        #expect(timeline.pendingPermissions.isEmpty)
        guard case .work(let section) = timeline.rows.last, case .tool(let call) = section.entries.first else {
            Issue.record("no work")
            return
        }
        #expect(!section.isRunning)
        #expect(call.status == .cancelled)
    }

    @Test func showsFailuresAndDividers() {
        let turn = Self.turn("t1").user("go").message("partial").failed("Rate limited")
        let entries = turn.events.map { RemoteTimelineEntry(event: $0) } + [RemoteTimelineEntry(event: .contextCompacted(
            AgentContextCompacted(threadId: Self.thread, turnId: "t1", timestamp: "2027-01-01T00:00:00Z")))]
        let timeline = AgentTimeline.build([AgentTurn(turnId: "t1", events: entries)], isRunning: false)
        // A failed turn has no reply: its message stays in the work, with the failure.
        #expect(timeline.rows.count == 3)
        guard case .work(let section) = timeline.rows[1] else { Issue.record("no work"); return }
        #expect(section.entries.map(\.id).count == 2)
        guard case .notice(let notice) = section.entries.last else { Issue.record("no notice"); return }
        #expect(notice.text == "The agent turn failed.")
        #expect(notice.detail == "Rate limited")
        guard case .divider(let divider) = timeline.rows[2] else { Issue.record("no divider"); return }
        #expect(divider.text == "Context compacted")
    }

    @Test func formatsDurationsAsTheDesktopDoes() {
        #expect(AgentDuration.format(4.25, fractional: true) == "4.2s" || AgentDuration.format(4.25, fractional: true) == "4.3s")
        #expect(AgentDuration.format(185, fractional: true) == "3m 5s")
        #expect(AgentDuration.format(3723, fractional: false) == "1h 2m 3s")
    }

    // MARK: Resync

    @Test func resyncsAfterTheDesktopStartsANewSession() async {
        let source = source(Self.turns(12))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }
        let before = model.transcript.turns.map(\.id)
        #expect(before == (3...12).map { "t\($0)" })

        // While the phone was away: t12 got another message and 14 more turns ended, more than a page holds.
        await source.store(Self.turn("t12", minute: 12.5).message("late").events,
                           projectId: Self.project, threadId: Self.thread)
        await source.store((13...26).flatMap { index in
            Self.turn("t\(index)", minute: Double(index)).user("q\(index)").message("a\(index)").completed().events
        }, projectId: Self.project, threadId: Self.thread)
        await source.sendResync(projectId: Self.project)

        await waitUntil { model.transcript.turns.last?.id == "t26" && model.transcript.turns.count == 24 }
        // Held turns before the pages stay; the pages replace the rest, t12 with its new message.
        #expect(model.transcript.turns.map(\.id) == (3...26).map { "t\($0)" })
        // A message after the turn ended stays in its work.
        #expect(texts(model).contains("worked[agent:late]"))
        let subscribes = await source.subscribeCount
        #expect(subscribes == 1)
        let requests = await source.historyRequests
        // The newest page, then the one before it, which reaches t12.
        #expect(requests.count == 3)
        #expect(requests.last?.before != nil)
    }

    @Test func keepsLiveTurnsOverOlderHistory() {
        var transcript = AgentTranscript()
        let live = Self.turn("t2", minute: 2).user("live").delta("streaming")
        transcript.apply(RemoteThreadEvents(
            threadId: Self.thread, events: live.events.map { RemoteTimelineEntry(event: $0) }, replace: true,
            turnId: "t2"))
        // A page read before the latest events arrived holds less of t2.
        let page = Self.turn("t1").user("one").completed().events + Self.turn("t2", minute: 2).user("live").events
        transcript.merge(
            newest: [RemoteThreadHistory(events: page.map { RemoteTimelineEntry(event: $0) }, start: 0, hasMore: false)],
            live: ["t2"])
        #expect(transcript.turns.map(\.id) == ["t1", "t2"])
        #expect(transcript.turns[1].events.count == live.events.count)
    }

    @Test func groupsEventsWithoutATurnWithTheTurnBefore() {
        let events = Self.turn("t1").user("a").events
            + [.threadModelChanged(AgentThreadModelChanged(
                providerId: "claude", model: "m2", threadId: Self.thread, timestamp: "2027-01-01T00:00:00Z"))]
            + Self.turn("t2").user("b").events
        let turns = AgentTranscript.group(events.map { RemoteTimelineEntry(event: $0) })
        #expect(turns.map(\.id) == ["t1", "t2"])
        #expect(turns[0].events.count == 3)
    }

    @Test func skipsEventTypesItDoesNotKnow() throws {
        let json = #"""
        [{"event":{"type":"somethingNew","threadId":"th","timestamp":"x"}},
         {"event":{"type":"turnStarted","threadId":"th","turnId":"t1","timestamp":"x"}}]
        """#
        let entries = try JSONDecoder().decode(LenientTimelineEntries.self, from: Data(json.utf8)).entries
        #expect(entries.count == 1)
        #expect(entries.first?.event.turnId == "t1")
    }

    @Test func showsALiveFailureOverTheHistory() async {
        let source = source(Self.turns(2))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        model.handle(.failed("The thread is not in the project."))
        #expect(model.loadState == .loaded)
        #expect(model.liveError == "The thread is not in the project.")
    }

    @Test func forgetsLiveTurnsOfAnEarlierVisit() async {
        let source = source(Self.turns(2))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let first = await start(model) { model.transcript.hasHistory }
        await source.send(Self.turn("t3", minute: 9).user("next").events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.transcript.turns.count == 3 }
        first.cancel()
        await first.value

        // While the screen was away, t3 ended and t4 started.
        await source.store(Self.turn("t3", minute: 9.5).message("answer").completed().events
            + Self.turn("t4", minute: 10).user("later").events, projectId: Self.project, threadId: Self.thread)
        let second = await start(model) { self.texts(model).contains("reply:answer") }
        defer { second.cancel() }
        #expect(model.transcript.turns.map(\.id) == ["t1", "t2", "t3", "t4"])
    }

    @Test func triesAFailedCatchUpAgain() async {
        let source = source(Self.turns(2))
        // A short delay, and an error that fails the first try alone: clearing the error after the first try would
        // race the retry's timer on a stalled runner.
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source,
                                     resyncRetryDelay: .milliseconds(10))
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        await source.failNextHistory(RemoteNotConnectedError())
        // t3 comes only from the catch-up: the new subscription brings the latest turn, t4.
        await source.store(Self.turn("t3", minute: 9).user("q3").message("a3").completed().events
            + Self.turn("t4", minute: 10).user("q4").events, projectId: Self.project, threadId: Self.thread)
        await source.sendResync(projectId: Self.project)
        await waitUntil { self.texts(model).contains("reply:a3") }
        #expect(model.transcript.turns.map(\.id) == ["t1", "t2", "t3", "t4"])
        // The newest page, the failed try and the retry.
        #expect(await source.historyRequests.count == 3)
        #expect(model.liveError == nil)
    }

    @Test func offersToRetryACatchUpThatFailedEveryTry() async {
        let source = source(Self.turns(2))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source,
                                     resyncRetryDelay: .milliseconds(10))
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        await source.setHistoryError(RemoteNotConnectedError())
        await source.store(Self.turn("t3", minute: 9).user("q3").message("a3").completed().events,
                           projectId: Self.project, threadId: Self.thread)
        await source.sendResync(projectId: Self.project)
        await waitUntil { model.canRetryCatchUp }
        #expect(model.liveError != nil)

        await source.setHistoryError(nil)
        model.retryCatchUp()
        await waitUntil { self.texts(model).contains("reply:a3") }
        #expect(model.liveError == nil)
        #expect(!model.canRetryCatchUp)
    }

    @Test func doesNotKeepAToolOutputFetchedWhileTheCallRan() async throws {
        let turn = Self.turn("t1").user("go")
        turn.toolStarted("c1", "mcp__beutl__apply_edit")
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.timeline.rows.count == 2 }
        defer { task.cancel() }

        let running = try await model.toolOutput("c1", isFinished: false)
        #expect(running.outputs.isEmpty)
        await source.send(Self.turn("t1", minute: 1).toolCompleted("c1", output: "done", status: "completed")
            .completed().events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { !model.isRunning }
        let finished = try await model.toolOutput("c1")
        #expect(finished.outputs.first?.text == "done")
    }

    @Test func stopsCatchingUpWhenTheThreadIsLeft() async {
        let source = source(Self.turns(2))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }

        await source.setHistoryError(RemoteNotConnectedError())
        await source.sendResync(projectId: Self.project)
        await waitForRequests(source, 2)
        task.cancel()
        await task.value
        let requests = await source.historyRequests.count
        // Past the two seconds a retry waits.
        try? await Task.sleep(for: .seconds(2.5))
        let after = await source.historyRequests.count
        #expect(after == requests)
    }

    @Test func catchesUpPastATurnTheNewSubscriptionReplaced() async {
        let long = Self.turn("t12", minute: 12).user("long")
        for index in 0..<10 { long.toolStarted("c\(index)", "tool\(index)").toolCompleted("c\(index)", output: "ok") }
        long.message("done").completed()
        let source = source(Self.turns(11) + long.events)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }
        #expect(model.transcript.turns.map(\.id) == (3...12).map { "t\($0)" })

        // t12 got one more message, and the newest page now holds only t12 and the end of t11. The new
        // subscription replaces t12, so the catch-up reads on until a turn it did not replace.
        await source.store(Self.turn("t12", minute: 13).message("late").events,
                           projectId: Self.project, threadId: Self.thread)
        await source.setMaxPageEvents(long.events.count + 2)
        // The desktop answers the catch-up after it sends the new subscription's turn. Without the hold, a busy
        // runner can hand the model the first page before that turn, and the catch-up rightly stops at t12.
        await source.holdHistory()
        await source.sendResync(projectId: Self.project)
        await waitUntil { model.transcript.turns.last?.events.count == long.events.count + 1 }
        await source.releaseHistory()
        await waitForRequests(source, 3)
        await waitUntil { model.transcript.turns.last?.events.count == long.events.count + 1 }
        #expect(model.transcript.turns.map(\.id) == (3...12).map { "t\($0)" })
    }

    @Test func theFakeFollowsTheTurnsItStores() async {
        let source = source(Self.turn("t1").user("go").events, running: true)
        await source.store(Self.turn("t1", minute: 1).completed().events, projectId: Self.project, threadId: Self.thread)
        let updates = await source.subscribe(projectId: Self.project, threadId: Self.thread)
        for await update in updates {
            guard case .subscribed(let result) = update else { continue }
            #expect(!result.isRunning)
            break
        }
    }

    // MARK: Going back

    @Test(arguments: [
        (to: "t4", left: ["t2", "t3"]),
        (to: "t2", left: []),
        // Older than every turn held.
        (to: "t1", left: []),
    ])
    func goingBackDropsATurnAndEveryLaterOne(to turnId: String, left: [String]) {
        var transcript = AgentTranscript()
        let entries = Self.turns(5).filter { $0.turnId != "t1" }.map { RemoteTimelineEntry(event: $0) }
        transcript.merge(newest: [RemoteThreadHistory(events: entries, start: 4, hasMore: true)], live: [])
        transcript.rewind(to: turnId)
        #expect(transcript.turns.map(\.id) == left)
        // The positions of what is left may have moved.
        #expect(!transcript.hasHistory)
        #expect(transcript.hasEarlier == !left.isEmpty)
    }

    @Test func goingBackShowsAtOnceAndReadsTheTurnsLeftAgain() async {
        // After each turn its session ends, which the desktop forgets when it goes back.
        let events = (1...24).flatMap { index in
            Self.turn("t\(index)", minute: Double(index)).user("q\(index)").message("a\(index)").completed().events
                + [.sessionStateChanged(AgentSessionStateChanged(
                    state: "ended", threadId: Self.thread, turnId: "t\(index)", timestamp: "2027-01-01T00:00:00Z"))]
        }
        let source = source(events)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }
        await model.loadEarlier()
        #expect(model.transcript.turns.map(\.id) == (5...24).map { "t\($0)" })

        // t23 is tried again: the turn in its place follows the turns left, before any history comes in.
        let again = Self.turn("t25", minute: 30).user("q23").events
        await source.holdHistory()
        await source.rewind(to: "t23", projectId: Self.project, threadId: Self.thread)
        await source.send(again, projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.transcript.turns.last?.id == "t25" }
        #expect(model.transcript.turns.map(\.id) == (5...22).map { "t\($0)" } + ["t25"])
        // The button for earlier activity stays, and does nothing until the positions are known again.
        #expect(model.hasEarlier)
        await waitForRequests(source, 3)
        await model.loadEarlier()
        #expect(await source.historyRequests.count == 3)

        // It reads back as far as the turns held did, and what is before them follows without a gap or a repeat.
        await source.releaseHistory()
        await waitUntil { model.transcript.hasHistory }
        #expect(model.transcript.turns.contains { $0.id == "t5" })
        #expect(model.hasEarlier)
        while model.hasEarlier { await model.loadEarlier() }
        let kept = events.filter { event in
            if case .sessionStateChanged = event { false } else { !["t23", "t24"].contains(event.turnId) }
        }
        #expect(model.transcript.turns.flatMap(\.events).map(\.event) == kept + again)
    }

    @Test func goingBackPastTheTurnsHeldLoadsTheOnesBeforeThem() async {
        let source = source(Self.turns(40))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }
        #expect(model.transcript.turns.first?.id == "t31")

        await source.holdHistory()
        await source.rewind(to: "t30", projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.transcript.turns.isEmpty }
        // Not an empty conversation: the turns left are on their way.
        #expect(model.loadState == .loading)

        await source.releaseHistory()
        await waitUntil { model.transcript.hasHistory }
        #expect(model.loadState == .loaded)
        #expect(model.transcript.turns.map(\.id) == (20...29).map { "t\($0)" })
        #expect(model.hasEarlier)
        // One page is enough where nothing was held.
        #expect(await source.historyRequests.count == 2)
    }

    @Test func goingBackPastTheTurnsHeldSaysWhenTheOnesBeforeThemDoNotLoad() async {
        let source = source(Self.turns(40))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source,
                                     resyncRetryDelay: .milliseconds(1))
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        await source.setHistoryError(RemoteRPCError(code: RemoteErrorCodes.internalError, message: "Disk error."))
        await source.rewind(to: "t30", projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.loadState == .failed("Disk error.") }
        // The empty screen has its own Try Again.
        #expect(model.liveError == nil)

        await source.setHistoryError(nil)
        await model.retry()
        #expect(model.loadState == .loaded)
        #expect(model.transcript.turns.map(\.id) == (20...29).map { "t\($0)" })
    }

    @Test func goingBackToTheFirstMessageLeavesAnEmptyConversation() async {
        let source = source(Self.turns(2))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await start(model) { model.transcript.hasHistory }
        defer { task.cancel() }

        // Nothing is left to wait for.
        await source.holdHistory()
        await source.rewind(to: "t1", projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.transcript.turns.isEmpty }
        #expect(model.loadState == .loaded)
        #expect(model.timeline.rows.isEmpty)
        await source.releaseHistory()
        await waitUntil { model.transcript.hasHistory }
        #expect(model.loadState == .loaded)
        #expect(!model.hasEarlier)
    }

    @Test func aPageOnItsWayDoesNotBringTheTurnsBack() async {
        let source = source(Self.turns(3))
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        await source.holdHistory()
        let task = await start(model) { model.transcript.turns.map(\.id) == ["t3"] }
        defer { task.cancel() }
        await waitForRequests(source, 1)

        // The desktop had read the first page already when it went back, and it comes in after the next one.
        await source.answerNewHistoryFirst()
        await source.rewind(to: "t2", projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.transcript.hasHistory }
        #expect(model.transcript.turns.map(\.id) == ["t1"])
        await source.releaseHistory()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.transcript.turns.map(\.id) == ["t1"])
    }

    // MARK: Row IDs and tool rows

    private static func entries(_ turn: FakeTurn, cut: Set<Int> = []) -> [RemoteTimelineEntry] {
        turn.events.enumerated().map { RemoteTimelineEntry(event: $1, isCut: cut.contains($0) ? true : nil) }
    }

    private static func tools(_ timeline: AgentTimeline) -> [AgentToolCall] {
        timeline.rows.flatMap { row -> [AgentToolCall] in
            guard case .work(let section) = row else { return [] }
            return section.entries.compactMap { if case .tool(let call) = $0 { call } else { nil } }
        }
    }

    @Test func keepsRowIdsWhenOlderTurnsComeIn() {
        let older = Self.turn("t1").user("one").toolStarted("c0", "Read").toolCompleted("c0", output: "ok")
            .message("a").completed()
        let newer = Self.turn("t2", minute: 1).user("two").toolStarted("c1", "Bash")
        let alone = AgentTimeline.build([AgentTurn(turnId: "t2", events: Self.entries(newer))], isRunning: true)
        let both = AgentTimeline.build([
            AgentTurn(turnId: "t1", events: Self.entries(older)),
            AgentTurn(turnId: "t2", events: Self.entries(newer)),
        ], isRunning: true)
        #expect(Self.tools(alone).last?.id == Self.tools(both).last?.id)
        #expect(alone.rows.map(\.id).suffix(2) == both.rows.map(\.id).suffix(2))
    }

    @Test func keepsRowIdsWhenAnEarlierPartOfTheirTurnComesIn() {
        // The user writes again while the turn runs. Thoughts, answers and the user's messages have no IDs.
        let turn = Self.turn("t1").user("go")
        for part in 1...2 {
            turn.reasoning("before \(part)").tool("c\(part)", "Read", output: "ok")
                .message("said \(part)", id: "m\(part)")
                .permission("r\(part)", tool: "Bash").permissionResolved("r\(part)", decision: "allowOnce")
                .reasoning("after \(part)")
            if part == 1 { turn.user("and this") }
        }
        turn.message("done", id: "end").completed()

        // Every row and step with its ID. A call whose start is not held has no name yet.
        func lines(_ events: ArraySlice<RemoteTimelineEntry>) -> [String] {
            let rows = AgentTimeline.build([AgentTurn(turnId: "t1", events: Array(events))], isRunning: false).rows
            return rows.flatMap { row -> [String] in
                switch row {
                case .user(let message): return ["\(row.id) \(message.text)"]
                case .work(let section):
                    return [row.id] + section.entries.map {
                        if case .tool = $0 { $0.id } else { "\($0.id) \(Self.text($0))" }
                    }
                default: return [row.id]
                }
            }
        }
        let events = Self.entries(turn), whole = lines(events[...])
        #expect(Set(whole).count == whole.count)
        #expect(whole.count(where: { $0.hasPrefix("work/t1") }) == 2)
        for start in events.indices {
            let cut = lines(events[start...])
            #expect(whole.filter(Set(cut).contains) == cut, "from event \(start)")
        }
    }

    @Test func rowsThatBeginAtOneTimeHaveIdsOfTheirOwn() {
        let time = Self.start.formatted(.iso8601)
        let notices = ["one", "two"].map {
            AgentErrorNotice(message: $0, threadId: Self.thread, timestamp: time)
        }.map { RemoteTimelineEntry(event: .errorNotice($0)) }
        let ids = AgentTimeline.build([AgentTurn(turnId: nil, events: notices)], isRunning: false).rows.map(\.id)
        #expect(ids.count == 2)
        #expect(Set(ids).count == 2)
    }

    @Test func aGroupStaysOpenWhenEarlierCallsJoinIt() {
        let calls = ["a", "b", "c"].map {
            AgentEntry.tool(AgentToolCall(id: $0, toolCallId: $0, name: $0, status: .completed))
        }
        let opened = AgentToolGroup(entries: Array(calls[1...])), joined = AgentToolGroup(entries: calls)
        #expect(joined.id != opened.id)
        #expect(joined.disclosureId(in: [opened.id]) == opened.id)
        #expect(joined.disclosureId(in: ["group/d"]) == joined.id)
    }

    @Test func keepsACutUpdateMarkedCut() {
        let turn = Self.turn("t1").user("go").toolStarted("c1", "Bash").toolUpdated("c1", "long output")
        // Only the update was cut.
        let timeline = AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(turn, cut: [turn.events.count - 1]))], isRunning: true)
        #expect(Self.tools(timeline).first?.isCut == true)
    }

    @Test func stopsToolsOfATurnWhoseStartIsOnAnEarlierPage() {
        // The page starts inside t1, after its start, and t2 runs now.
        let earlier = Self.turn("t1").toolStarted("c1", "Bash").completed()
        let running = Self.turn("t2", minute: 1).user("next")
        let timeline = AgentTimeline.build([
            AgentTurn(turnId: "t1", events: Self.entries(earlier)),
            AgentTurn(turnId: "t2", events: Self.entries(running)),
        ], isRunning: true)
        #expect(Self.tools(timeline).first?.status == .cancelled)
    }

    @Test func keepsImageOutputsInTheToolCallForItsDetail() {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let image = RemoteToolOutputPart(type: "image", mimeType: "image/png", data: png)
        let caption = RemoteToolOutputPart(type: "text", text: "Rendered frame 0:14")
        let turn = Self.turn("t1").user("go").toolStarted("c1", "mcp__beutl__export_frame")
            .toolCompleted("c1", outputs: [image, caption]).completed()
        let timeline = AgentTimeline.build([AgentTurn(turnId: "t1", events: Self.entries(turn))], isRunning: false)
        let call = Self.tools(timeline).first { $0.toolCallId == "c1" }
        #expect(call?.outputs == [image, caption])
        #expect(call?.hasImageOutput == true)
        #expect(call?.output == "Rendered frame 0:14")
        #expect(call?.canExpand == true)
        #expect(call?.canGroup == false)
        #expect(call?.symbol == "photo")
    }

    @Test func decodesToolOutputImagesAndReportsMissingDataAsUnavailable() throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let image = ToolOutputImage.decode(
            RemoteToolOutputPart(type: "image", mimeType: "image/png", data: png))
        #expect(image != nil)
        // A cut output leaves the binary out: there is no image to draw, so the detail can say it is unavailable.
        #expect(ToolOutputImage.decode(RemoteToolOutputPart(type: "image", mimeType: "image/png")) == nil)
        #expect(ToolOutputImage.decode(RemoteToolOutputPart(type: "image", data: "not base64")) == nil)
        #expect(ToolOutputImage.decode(RemoteToolOutputPart(type: "text", text: png)) == nil)
        #expect(ToolOutputImage.decode(RemoteToolOutputPart(type: "image", data: png)) != nil)
    }
}

@MainActor
struct AgentProjectModelTests {
    @Test func opensTheProjectAndSortsPinnedThreadsFirst() async {
        let source = FakeAgentSource.sample(now: Date(timeIntervalSince1970: 1_800_000_000))
        let model = AgentProjectModel(projectId: "launch-teaser", source: source)
        await model.open()
        #expect(model.loadState == .loaded)
        #expect(model.threads.map(\.id) == [
            FakeAgentSource.introThread, FakeAgentSource.reviewThread, FakeAgentSource.compareThread,
            FakeAgentSource.styleThread, FakeAgentSource.formThread, FakeAgentSource.gradeThread,
            FakeAgentSource.musicThread,
        ])
        #expect(AgentThreadRow(thread: model.threads[0]).providerLine == "Claude Code · claude-opus-5-5")
        let opens = await source.openCount
        #expect(opens == 1)
    }

    @Test func opensOnTheFirstThread() async {
        let model = AgentProjectModel(projectId: "launch-teaser", source: FakeAgentSource.sample())
        #expect(model.selection == nil)
        await model.open()
        #expect(model.selection == .thread(FakeAgentSource.introThread))
        #expect(model.newThread == nil)
    }

    @Test func opensANewThreadInAProjectWithoutThreads() async {
        let model = AgentProjectModel(projectId: "product-demo", source: FakeAgentSource.sample())
        await model.open()
        #expect(model.threads.isEmpty)
        #expect(model.selection == .newThread)
        #expect(model.newThread != nil)
    }

    @Test func anAgentWorksWhileOneOfTheThreadsIsNotIdle() async {
        let busy = AgentProjectModel(projectId: "launch-teaser", source: FakeAgentSource.sample())
        #expect(!busy.agentWorks)
        await busy.open()
        #expect(busy.agentWorks)

        let withoutThreads = AgentProjectModel(projectId: "product-demo", source: FakeAgentSource.sample())
        await withoutThreads.open()
        #expect(!withoutThreads.agentWorks)
    }

    @Test func opensOnTheThreadAskedForWhileItIsListed() async {
        let asked = AgentProjectModel(
            projectId: "launch-teaser", source: FakeAgentSource.sample(), threadId: FakeAgentSource.musicThread)
        await asked.open()
        #expect(asked.selection == .thread(FakeAgentSource.musicThread))

        let gone = AgentProjectModel(projectId: "launch-teaser", source: FakeAgentSource.sample(), threadId: "gone")
        await gone.open()
        #expect(gone.selection == .thread(FakeAgentSource.introThread))
    }

    @Test func switchesBetweenThreadsAndANewOne() async {
        let model = AgentProjectModel(projectId: "launch-teaser", source: FakeAgentSource.sample())
        await model.open()
        model.beginNewThread()
        #expect(model.selection == .newThread)
        let draft = model.newThread
        model.beginNewThread()
        #expect(model.newThread === draft)
        model.select(threadId: FakeAgentSource.gradeThread)
        #expect(model.selection == .thread(FakeAgentSource.gradeThread))
        #expect(model.selectedThreadId == FakeAgentSource.gradeThread)
        #expect(model.newThread == nil)
        // A refresh keeps the thread shown.
        await model.refreshThreads()
        #expect(model.selection == .thread(FakeAgentSource.gradeThread))
    }

    @Test func keepsAThreadJustStartedThatIsNotListedYet() async {
        let model = AgentProjectModel(projectId: "launch-teaser", source: FakeAgentSource.sample())
        await model.open()
        model.select(threadId: "just-started")
        await model.refreshThreads()
        #expect(model.selection == .thread("just-started"))
    }

    @Test func reportsAProjectItCannotOpen() async {
        let model = AgentProjectModel(projectId: "nope", source: FakeAgentSource())
        await model.open()
        guard case .failed = model.loadState else {
            Issue.record("expected a failure")
            return
        }
    }

    @Test func closesTheProjectWhenTheScreenGoes() async {
        let source = FakeAgentSource.sample()
        let model = AgentProjectModel(projectId: "launch-teaser", source: source)
        let task = Task { await model.run() }
        for _ in 0..<200 where model.loadState != .loaded { try? await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await task.value
        for _ in 0..<200 where await source.closeCount == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        let closes = await source.closeCount
        #expect(closes == 1)
    }

    @Test func opensTheProjectAgainToRefresh() async {
        let source = FakeAgentSource.sample()
        let model = AgentProjectModel(projectId: "launch-teaser", source: source)
        await model.open()
        // After a new session the desktop needs the project opened again.
        await model.refreshThreads()
        let opens = await source.openCount
        #expect(opens == 2)
        #expect(model.loadState == .loaded)
    }
}

struct MarkdownBlockTests {
    @Test func splitsBlocks() {
        let blocks = MarkdownBlock.parse("""
            # Title
            Some **bold** text
            on two lines.

            - one
            - two
              continued
            1. first

            ```swift
            let x = 1
            ```
            > quoted
            """)
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("Some **bold** text\non two lines."),
            .listItem(marker: "•", text: "one", indent: 0),
            .listItem(marker: "•", text: "two\ncontinued", indent: 0),
            .listItem(marker: "1.", text: "first", indent: 0),
            .code(language: "swift", text: "let x = 1"),
            .quote("quoted"),
        ])
    }

    @Test func keepsAnUnclosedFenceAsCode() {
        #expect(MarkdownBlock.parse("```\nwriting") == [.code(language: nil, text: "writing")])
    }

    @Test func readsCRLFLineBreaks() {
        #expect(MarkdownBlock.parse("# Title\r\nline\r\n- item") == [
            .heading(level: 1, text: "Title"), .paragraph("line"), .listItem(marker: "•", text: "item", indent: 0),
        ])
    }

    @Test func closesAFenceOnlyWithOneAsLong() {
        #expect(MarkdownBlock.parse("````md\n```\ninner\n```\n````") == [
            .code(language: "md", text: "```\ninner\n```"),
        ])
    }

    @Test func parsesTablesWithAlignmentAndEscapedPipes() {
        #expect(MarkdownBlock.parse("""
            | Track | Mood | Length |
            | :--- | :---: | ---: |
            | Paper Lanterns | Calm | 0:18 |
            | `A|B` | Upbeat | 0:18 |
            | A\\|B | Cinematic | 0:18 |
            """) == [
            .table(header: ["Track", "Mood", "Length"], alignments: [.leading, .center, .trailing], rows: [
                ["Paper Lanterns", "Calm", "0:18"],
                ["`A|B`", "Upbeat", "0:18"],
                ["A\\|B", "Cinematic", "0:18"],
            ]),
        ])
    }

    @Test func acceptsATableWithoutOuterPipesAndStopsAtABlankLine() {
        #expect(MarkdownBlock.parse("""
            Name | Value
            --- | ---
            Fade | 2 s

            after the table
            """) == [
            .table(header: ["Name", "Value"], alignments: [.leading, .leading], rows: [["Fade", "2 s"]]),
            .paragraph("after the table"),
        ])
    }

    @Test func leavesAMismatchedDelimiterAsParagraphs() {
        #expect(MarkdownBlock.parse("| A | B |\n| --- |\n| 1 | 2 |") == [
            .paragraph("| A | B |\n| --- |\n| 1 | 2 |"),
        ])
    }

    @Test func parsesTaskListsAndTheirContinuation() {
        #expect(MarkdownBlock.parse("""
            - [x] Found three tracks
            - [ ] Pick the outro
              with a second line
            1. [X] Place it
            """) == [
            .taskItem(isChecked: true, text: "Found three tracks", indent: 0),
            .taskItem(isChecked: false, text: "Pick the outro\nwith a second line", indent: 0),
            .taskItem(isChecked: true, text: "Place it", indent: 0),
        ])
    }

    @Test func readsSetextHeadings() {
        #expect(MarkdownBlock.parse("Title\n===\n\nSubtitle\n---") == [
            .heading(level: 1, text: "Title"),
            .heading(level: 2, text: "Subtitle"),
        ])
    }

    @Test func keepsBackslashesLiteralInsideCodeSpans() {
        // A backslash before the closing backtick is part of the code text, not an escape of the backtick.
        #expect(MarkdownBlock.parse("Name | Value\n--- | ---\n`C:\\` | ready") == [
            .table(header: ["Name", "Value"], alignments: [.leading, .leading], rows: [["`C:\\`", "ready"]]),
        ])
    }

    @Test func keepsUnmatchedBacktickTextWhenTheRowEndsWithAPipe() {
        #expect(MarkdownBlock.parse("| A | B | C |\n| --- | --- | --- |\n| a | `b | c |") == [
            .table(
                header: ["A", "B", "C"], alignments: [.leading, .leading, .leading],
                rows: [["a", "`b | c |", ""]]),
        ])
    }

    @Test func showsImageAltTextWithoutItsLink() {
        let text = MarkdownBlock.inline("Before ![a frame](https://beutl.net/frame.png) after")
        #expect(String(text.characters) == "Before a frame after")
        #expect(text.runs.allSatisfy { $0.imageURL == nil })
    }
}

struct MarkdownLinkTests {
    @Test func keepsOnlyWebAndMailLinks() {
        let text = MarkdownBlock.inline("[web](https://beutl.net) [app](someapp://do) [mail](mailto:a@b.c)")
        let links = text.runs.compactMap(\.link).map(\.absoluteString)
        #expect(links == ["https://beutl.net", "mailto:a@b.c"])
    }
}
