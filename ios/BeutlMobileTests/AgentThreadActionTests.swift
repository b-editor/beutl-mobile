import Foundation
import Testing
@testable import BeutlMobile

/// Sending, stopping, starting threads and answering requests from the agent screen (`threads.write`), over the fake
/// source, which answers as the desktop does.
@MainActor
struct AgentThreadActionTests {
    private static let project = "p"
    private static let thread = "th"
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func turn(_ id: String, minute: Double = 0) -> FakeTurn {
        FakeTurn(threadId: thread, turnId: id, at: start.addingTimeInterval(minute * 60))
    }

    private func source(_ events: [AgentTimelineEvent] = [], running: Bool = false) -> FakeAgentSource {
        let summary = RemoteThreadSummary(
            id: Self.thread, title: "T", provider: "claude", isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: Self.start.formatted(.iso8601))
        let project = RemoteProject(
            id: Self.project, name: "P", path: "/p.bep", isMissing: false, threadCount: 1, unreadThreadCount: 0,
            agentState: .idle, isOpen: true)
        return FakeAgentSource(projects: [project], threads: [Self.project: [
            FakeAgentSource.Thread(summary: summary, events: events, isRunning: running),
        ]])
    }

    /// Runs the model until `condition` holds, then leaves it running in the returned task.
    private func run(_ model: AgentThreadModel, until condition: @escaping @MainActor () -> Bool) async
        -> Task<Void, Never>
    {
        let task = Task { await model.run() }
        await waitUntil(condition)
        return task
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    private func userTexts(_ model: AgentThreadModel) -> [String] {
        model.timeline.rows.compactMap {
            if case .user(let message) = $0 { message.text } else { nil }
        }
    }

    private func resolutions(_ model: AgentThreadModel) -> [String] {
        model.timeline.rows.flatMap { row -> [String] in
            guard case .work(let work) = row else { return [] }
            return work.entries.compactMap { if case .resolution(let r) = $0 { r.text } else { nil } }
        }
    }

    private static func rpc(_ code: Int) -> RemoteRPCError { RemoteRPCError(code: code, message: "refused") }

    // MARK: Send and stop

    @Test func sendsTheDraftAndShowsItsTurn() async {
        let done = Self.turn("t1").user("hello")
        done.completed()
        let source = source(done.events)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { model.loadState == .loaded }
        defer { task.cancel() }

        model.draft = "  Make the intro shorter \n"
        await model.send()
        #expect(await source.actions == [.send(threadId: Self.thread, text: "Make the intro shorter")])
        #expect(model.draft.isEmpty)
        #expect(model.actionError == nil)
        await waitUntil { userTexts(model) == ["hello", "Make the intro shorter"] }
        #expect(model.isRunning)
    }

    @Test func keepsTheDraftAndSaysWhyWhenTheDesktopRefuses() async {
        let source = source()
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        model.draft = "Hi"

        await source.failNextAction(Self.rpc(AgentActionError.projectNotLoaded))
        await model.send()
        #expect(model.draft == "Hi")
        #expect(model.actionError == "The project isn’t open on the desktop. Go back and open it again.")

        await source.failNextAction(Self.rpc(AgentActionError.threadBusy))
        await model.send()
        #expect(model.draft == "Hi")
        #expect(model.actionError == "The thread is busy on the desktop. Try again in a moment.")

        // The next send that goes through puts the message away.
        await model.send()
        #expect(model.actionError == nil)
        #expect(model.draft.isEmpty)
    }

    @Test func countsAMessageQueuedBehindTheRunningTurn() async {
        let running = Self.turn("t1").user("first")
        let source = source(running.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { model.isRunning }
        defer { task.cancel() }

        model.draft = "then this"
        await model.send()
        #expect(model.queuedMessages == 1)
        #expect(model.draft.isEmpty)

        // The queued message starts the next turn.
        let next = Self.turn("t2", minute: 1).user("then this")
        await source.send(next.events, projectId: Self.project, threadId: Self.thread)
        await waitUntil { model.queuedMessages == 0 }
    }

    @Test func stopsTheRunningTurn() async {
        let running = Self.turn("t1").user("go")
        let source = source(running.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { model.isRunning }
        defer { task.cancel() }

        await model.stop()
        #expect(await source.actions == [.cancel(threadId: Self.thread)])
        await waitUntil { !model.isRunning }
        #expect(model.actionError == nil)
    }

    // MARK: New threads

    @Test func startsAThreadOnTheChosenModelWithItsFirstMessage() async {
        let source = source()
        let project = AgentProjectModel(projectId: Self.project, source: source)
        let draft = project.makeNewThread()
        await draft.load()
        // The desktop's default provider, with its default model and that model's effort.
        #expect(draft.providerId == "claude")
        #expect(draft.modelId == "claude-opus-5-5")
        #expect(draft.effort == "high")
        #expect(draft.providerLine == "Claude Code · Claude Opus 5.5 · High")

        draft.choose(providerId: "codex", modelId: "gpt-6.2")
        #expect(draft.effort == "medium")
        draft.effort = "xhigh"
        #expect(!draft.canStart)
        draft.draft = "Color grade the B-roll"
        let id = await draft.start(in: project)

        #expect(id == "new-thread-1")
        #expect(await source.actions == [
            .create(providerId: "codex", model: "gpt-6.2", effort: "xhigh"),
            .send(threadId: "new-thread-1", text: "Color grade the B-roll"),
        ])
        #expect(draft.draft.isEmpty)
        #expect(project.threadModel(for: "new-thread-1").draft.isEmpty)
    }

    @Test func keepsTheFirstMessageWhenTheThreadCannotBeMade() async {
        let source = source()
        let project = AgentProjectModel(projectId: Self.project, source: source)
        let draft = project.makeNewThread()
        await draft.load()
        draft.draft = "Hi"
        await source.failNextAction(Self.rpc(AgentActionError.threadBusy))
        let id = await draft.start(in: project)
        #expect(id == nil)
        #expect(draft.draft == "Hi")
        #expect(draft.actionError == "The thread is busy on the desktop. Try again in a moment.")
    }

    @Test func offersNoStartOnAProviderTheDesktopLacks() async {
        let source = source()
        await source.setProviders(RemoteAgentProviders(providers: [
            RemoteAgentProvider(id: "gemini", name: "Gemini CLI", isAvailable: false, models: []),
            RemoteAgentProvider(id: "codex", name: "Codex", isAvailable: true, models: [
                RemoteAgentModel(id: "gpt-6.2", name: "GPT-6.2", reasoningEfforts: []),
            ]),
        ]))
        let draft = AgentNewThreadModel(projectId: Self.project, source: source)
        await draft.load()
        // With no default set, the first provider the desktop has set up.
        #expect(draft.providerId == "codex")
        #expect(draft.effort == nil)
        draft.choose(providerId: "gemini")
        draft.draft = "Hi"
        #expect(!draft.canStart)
    }

    // MARK: Approvals and questions

    @Test func approvesAPermission() async {
        let turn = Self.turn("t1").user("go").permission("r1", tool: "mcp__beutl__export_frame")
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { !model.pendingPermissions.isEmpty }
        // Away from the live events, the card goes as soon as the desktop takes the answer, before its event.
        task.cancel()
        await task.value

        await model.resolvePermission(model.pendingPermissions[0], decision: "allowAlways")
        #expect(await source.actions == [.respond(requestId: "r1", decision: .allowAlways)])
        #expect(model.pendingPermissions.isEmpty)
        #expect(model.actionError == nil)
        let again = await run(model) { resolutions(model) == ["Allow for session · export_frame"] }
        again.cancel()
    }

    @Test func answersAQuestion() async {
        let turn = Self.turn("t1").user("go").question("r2", "Which?", options: ["A", "B"])
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { model.pendingQuestion != nil }
        task.cancel()
        await task.value

        await model.answer(model.pendingQuestion!, answers: ["q1": ["B"]])
        #expect(await source.actions == [.answer(requestId: "r2", answers: ["q1": ["B"]])])
        #expect(model.pendingQuestion == nil)
        let again = await run(model) { resolutions(model) == ["Answered"] }
        again.cancel()
    }

    @Test func showsAnAnswerGivenOnTheDesktopFirstAsResolved() async {
        let turn = Self.turn("t1").user("go").permission("r1", tool: "mcp__beutl__export_frame")
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { !model.pendingPermissions.isEmpty }
        defer { task.cancel() }
        let request = model.pendingPermissions[0]

        // The desktop answers first; its event has not reached the phone when the phone answers too.
        let desktop = Self.turn("t1", minute: 1).permissionResolved("r1", decision: "rejectOnce")
        await source.store(desktop.events, projectId: Self.project, threadId: Self.thread)
        await model.resolvePermission(request, decision: "allowOnce")
        // The desktop refuses the later answer with -32018: the card goes, quietly.
        #expect(model.pendingPermissions.isEmpty)
        #expect(model.actionError == nil)

        // The event then says how it was answered.
        await source.sendResync(projectId: Self.project)
        await waitUntil { resolutions(model) == ["Reject once · export_frame"] }
        #expect(model.actionError == nil)
    }

    @Test func keepsTheCardWhenAnAnswerFails() async {
        let turn = Self.turn("t1").user("go").question("r2", "Which?", options: ["A", "B"])
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { model.pendingQuestion != nil }
        defer { task.cancel() }

        await source.failNextAction(Self.rpc(AgentActionError.projectNotLoaded))
        await model.answer(model.pendingQuestion!, answers: ["q1": ["A"]])
        #expect(model.pendingQuestion?.requestId == "r2")
        #expect(model.actionError == "The project isn’t open on the desktop. Go back and open it again.")
        #expect(model.respondingRequestId == nil)
    }

    @Test func answersOnlyOnceWhileAnAnswerIsOnItsWay() async {
        let turn = Self.turn("t1").user("go").permission("r1", tool: "Bash")
        let source = source(turn.events, running: true)
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await run(model) { !model.pendingPermissions.isEmpty }
        defer { task.cancel() }
        let request = model.pendingPermissions[0]

        await source.holdActions()
        let first = Task { await model.resolvePermission(request, decision: "allowOnce") }
        await waitUntil { model.respondingRequestId == "r1" }
        // A second tap while the first answer is on its way does nothing.
        let second = Task { await model.resolvePermission(request, decision: "rejectOnce") }
        for _ in 0..<20 { await Task.yield() }
        await source.releaseActions()
        await first.value
        await second.value
        #expect(await source.actions == [.respond(requestId: "r1", decision: .allowOnce)])
    }
}
