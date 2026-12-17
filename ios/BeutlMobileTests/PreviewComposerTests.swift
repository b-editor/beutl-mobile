import Foundation
import Testing
@testable import BeutlMobile

/// The preview's composer: what it sends to (what the agent screen shows), whose draft it holds, and which screen
/// follows a send, over the fake source, which answers as the desktop does.
@MainActor
struct PreviewComposerTests {
    private static let project = "p"
    private static let thread = "th"

    private func source() -> FakeAgentSource {
        let summary = RemoteThreadSummary(
            id: Self.thread, title: "T", provider: "claude", isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: Date(timeIntervalSince1970: 1_800_000_000).formatted(.iso8601))
        let project = RemoteProject(
            id: Self.project, name: "P", path: "/p.bep", isMissing: false, threadCount: 1, unreadThreadCount: 0,
            agentState: .idle, isOpen: true)
        return FakeAgentSource(projects: [project], threads: [Self.project: [
            FakeAgentSource.Thread(summary: summary, events: []),
        ]])
    }

    private static func rpc(_ code: Int) -> RemoteRPCError { RemoteRPCError(code: code, message: "refused") }

    /// A project model opened on the desktop, showing its only thread.
    private func opened(_ source: FakeAgentSource) async -> AgentProjectModel {
        let model = AgentProjectModel(projectId: Self.project, source: source)
        await model.open()
        #expect(model.selection == .thread(Self.thread))
        return model
    }

    // MARK: The target

    @Test func sendsToWhatTheAgentScreenShows() async {
        let model = await opened(source())
        #expect(model.composerTarget == .thread(Self.thread))
        model.beginNewThread()
        #expect(model.composerTarget == .newThread)
        model.select(threadId: Self.thread)
        #expect(model.composerTarget == .thread(Self.thread))
    }

    @Test func typingWithNothingShownBeginsANewThreadsDraft() async {
        let model = AgentProjectModel(projectId: Self.project, source: source())
        #expect(model.composerTarget == .noThread)
        #expect(model.composerDraft.isEmpty)
        model.composerDraft = "H"
        #expect(model.selection == .newThread)
        #expect(model.composerTarget == .newThread)
        #expect(model.newThread?.draft == "H")
    }

    @Test func keepsEachTargetsUnsentText() async {
        let model = await opened(source())
        model.composerDraft = "Trim the intro"
        // The agent screen's own composer holds the same text.
        #expect(model.threadModel(for: Self.thread).draft == "Trim the intro")
        model.beginNewThread()
        #expect(model.composerDraft.isEmpty)
        model.composerDraft = "Start over"
        #expect(model.newThread?.draft == "Start over")
        model.select(threadId: Self.thread)
        #expect(model.composerDraft == "Trim the intro")
    }

    // MARK: Sending

    @Test func sendingToAThreadSwitchesToTheAgent() async {
        let source = source()
        let model = await opened(source)
        model.composerDraft = " Make the title bigger "
        #expect(await model.sendFromComposer() == .agent)
        #expect(await source.actions == [.send(threadId: Self.thread, text: "Make the title bigger")])
        #expect(model.composerDraft.isEmpty)
    }

    @Test func startingTheNewThreadsDraftSwitchesToItsThread() async {
        let source = source()
        let model = await opened(source)
        model.beginNewThread()
        let draft = try! #require(model.newThread)
        await draft.load()
        draft.choose(providerId: "codex", modelId: "gpt-6.2")
        model.composerDraft = "Color grade the B-roll"
        #expect(await model.sendFromComposer() == .agent)
        // On the draft's chosen model, as the new-thread screen starts it.
        #expect(await source.actions == [
            .create(providerId: "codex", model: "gpt-6.2", effort: "medium"),
            .send(threadId: "new-thread-1", text: "Color grade the B-roll"),
        ])
        #expect(model.selection == .thread("new-thread-1"))
        #expect(model.composerDraft.isEmpty)
    }

    @Test func sendsNothingWithNothingShown() async {
        let source = source()
        let model = AgentProjectModel(projectId: Self.project, source: source)
        #expect(await model.sendFromComposer() == .preview)
        #expect(await source.actions.isEmpty)
    }

    @Test func attachesTheMarkedFrameToTheMessageAndClearsItAfterSending() async {
        let source = source()
        let model = await opened(source)
        let rectangle = RemoteFrameRectangle(x: 120, y: 80, width: 640, height: 360)
        let frame = RemoteFrameAttachment(time: 12.5, jpeg: "anBn", rectangle: rectangle)
        model.composerFrame = frame
        model.composerDraft = "Tighten this area"

        #expect(model.composerFrame == frame)
        #expect(await model.sendFromComposer() == .agent)
        #expect(await source.sentFrames == [frame])
        #expect(model.composerFrame == nil)
        #expect(model.composerDraft.isEmpty)

        model.beginNewThread()
        await model.newThread?.load()
        model.newThread?.choose(providerId: "codex", modelId: "gpt-6.2")
        model.composerFrame = frame
        model.composerDraft = "Start with this frame"
        #expect(await model.sendFromComposer() == .agent)
        #expect(await source.sentFrames == [frame, frame])
        #expect(model.composerFrame == nil)
    }

    @Test func startsANewThreadWithTheFrameSubmittedBeforeALaterEdit() async {
        let source = source()
        let model = await opened(source)
        model.beginNewThread()
        let draft = try! #require(model.newThread)
        await draft.load()
        draft.choose(providerId: "codex", modelId: "gpt-6.2")
        let submitted = RemoteFrameAttachment(time: 1, jpeg: "anBn")
        let later = RemoteFrameAttachment(time: 2, jpeg: "YmNk")
        draft.draft = "Start with this frame"
        draft.frame = submitted
        await source.holdActions()
        let sending = Task { await model.sendFromComposer() }
        while !(await source.hasHeldActions) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        draft.frame = later
        await source.releaseActions()

        #expect(await sending.value == .agent)
        #expect(await source.sentFrames == [submitted])
        #expect(model.selection == .thread("new-thread-1"))
        #expect(model.composerFrame == later)
    }

    @Test func staysOnThePreviewWhenTheDesktopRefuses() async {
        let source = source()
        let model = await opened(source)
        model.composerDraft = "Hi"

        await source.failNextAction(Self.rpc(AgentActionError.projectNotLoaded))
        #expect(await model.sendFromComposer() == .preview)
        #expect(model.composerDraft == "Hi")
        #expect(model.threadModel(for: Self.thread).actionError
            == "The project isn’t open on the desktop. Go back and open it again.")

        await source.failNextAction(Self.rpc(AgentActionError.threadBusy))
        #expect(await model.sendFromComposer() == .preview)
        #expect(model.composerDraft == "Hi")
        #expect(model.threadModel(for: Self.thread).actionError
            == "The thread is busy on the desktop. Try again in a moment.")
    }

    @Test func staysOnThePreviewWhenTheNewThreadCannotBeMade() async {
        let source = source()
        let model = await opened(source)
        model.beginNewThread()
        await model.newThread?.load()
        model.composerDraft = "Hi"

        await source.failNextAction(Self.rpc(AgentActionError.threadBusy))
        #expect(await model.sendFromComposer() == .preview)
        #expect(model.selection == .newThread)
        #expect(model.composerDraft == "Hi")
        #expect(model.newThread?.actionError == "The thread is busy on the desktop. Try again in a moment.")
    }
}
