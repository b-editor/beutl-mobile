import AVFoundation
import Foundation
import Testing
@testable import BeutlMobile

/// The demo's desktop, which plays its own part: replies, approvals, exports and new projects.
@MainActor
struct DemoTests {
    private let status = DemoDesktop.makeStatus(pace: .zero)
    private var agent: any AgentSource { status.agent }

    private func thread(_ projectId: String, _ threadId: String) async throws -> RemoteThreadSummary {
        try #require(try await agent.listThreads(projectId: projectId).first { $0.id == threadId })
    }

    private func project(_ id: String) async throws -> RemoteProject {
        try #require(try await status.projects.listProjects().first { $0.id == id })
    }

    /// The thread's events of its latest turns, oldest first.
    private func events(_ projectId: String, _ threadId: String) async throws -> [AgentTimelineEvent] {
        try await agent.history(projectId: projectId, threadId: threadId, before: nil, maxTurns: 10).events.map(\.event)
    }

    private func completedTurns(_ projectId: String, _ threadId: String) async throws -> Int {
        try await events(projectId, threadId).count { if case .turnCompleted = $0 { true } else { false } }
    }

    private func waitUntilIdle(_ projectId: String, _ threadId: String) async throws {
        let agent = agent
        try await eventually("the agent to finish") {
            let threads = try? await agent.listThreads(projectId: projectId)
            return threads?.first { $0.id == threadId }?.state == .idle
        }
    }

    /// The text of the last message the agent sent.
    private func lastMessage(_ projectId: String, _ threadId: String) async throws -> String? {
        try await events(projectId, threadId).reversed().lazy.compactMap {
            if case .assistantMessageCompleted(let message) = $0 { message.text } else { nil }
        }.first
    }

    // MARK: Starting and leaving

    @Test func startsSignedInWithAnOnlineDesktopAndLeavesNothingBehind() async throws {
        let chosen = HostSelectionStore().remembered
        let demo = DemoMode()
        #expect(!demo.isActive)
        demo.start()
        let session = try #require(demo.session)
        #expect(session.account.state == .signedIn)
        await session.hosts.refresh()
        let host = try #require(session.hosts.selectedHost)
        #expect(host.isOnline)
        #expect(session.hosts.controlState(of: host) == .connected)
        // Another desktop picked in the demo is not the one the user's own list opens with.
        session.hosts.select(try #require(session.hosts.hosts.last))
        #expect(HostSelectionStore().remembered == chosen)

        demo.end()
        #expect(demo.session == nil)
        demo.start()
        #expect(demo.session?.account !== session.account)
    }

    @Test func theListCountsTheThreadsAProjectHas() async throws {
        for project in try await status.projects.listProjects() {
            let threads = try await agent.listThreads(projectId: project.id)
            #expect(project == project.counting(threads), "\(project.name)")
        }
        #expect(try await project("launch-teaser").agentState == .needsApproval)
    }

    // MARK: The agent

    @Test func answersAMessageAndSaysThatItIsADemo() async throws {
        let id = try await agent.createThread(
            projectId: "product-demo", providerId: "claude", model: nil, reasoningEffort: nil)
        let sent = try await agent.send(
            projectId: "product-demo", threadId: id, text: "Make the title blue\nand bigger", frame: nil)
        #expect(sent.turnId != nil)
        try await waitUntilIdle("product-demo", id)

        #expect(try await completedTurns("product-demo", id) == 1)
        #expect(try await lastMessage("product-demo", id)?.contains("This is the demo") == true)
        #expect(try await thread("product-demo", id).title == "Make the title blue")
        #expect(try await project("product-demo").threadCount == 1)
        #expect(try await project("product-demo").agentState == .idle)
    }

    @Test func aMessageSentDuringATurnStartsTheNextOne() async throws {
        let status = DemoDesktop.makeStatus(pace: .milliseconds(20))
        let agent = status.agent
        let id = FakeAgentSource.gradeThread
        #expect(try await agent.send(projectId: "launch-teaser", threadId: id, text: "one", frame: nil).turnId != nil)
        #expect(try await agent.send(projectId: "launch-teaser", threadId: id, text: "two", frame: nil).isQueued == true)
        try await eventually("both turns to end") {
            let events = try? await agent.history(
                projectId: "launch-teaser", threadId: id, before: nil, maxTurns: 10).events
            // The sample's own turn, then the two.
            return events?.count { if case .turnCompleted = $0.event { true } else { false } } == 3
        }
    }

    @Test func stoppingATurnEndsItsReply() async throws {
        let status = DemoDesktop.makeStatus(pace: .milliseconds(50))
        let agent = status.agent
        let id = FakeAgentSource.gradeThread
        _ = try await agent.send(projectId: "launch-teaser", threadId: id, text: "one", frame: nil)
        #expect(try await agent.listThreads(projectId: "launch-teaser").first { $0.id == id }?.state == .working)
        try await agent.cancelTurn(projectId: "launch-teaser", threadId: id)
        #expect(try await agent.listThreads(projectId: "launch-teaser").first { $0.id == id }?.state == .idle)
        let count = try await agent.history(
            projectId: "launch-teaser", threadId: id, before: nil, maxTurns: 10).events.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await agent.history(
            projectId: "launch-teaser", threadId: id, before: nil, maxTurns: 10).events.count == count)
    }

    @Test(arguments: [
        (RemotePermissionDecision.allowOnce, "I checked the frame"), (.rejectOnce, "I did not render a frame"),
    ])
    func goesOnAfterAnApproval(_ decision: RemotePermissionDecision, says text: String) async throws {
        let id = FakeAgentSource.introThread
        try await agent.respondPermission(
            projectId: "launch-teaser", threadId: id, requestId: "perm-1", decision: decision)
        try await waitUntilIdle("launch-teaser", id)
        #expect(try await lastMessage("launch-teaser", id)?.contains(text) == true)
        #expect(try await completedTurns("launch-teaser", id) == 2)
        #expect(try await project("launch-teaser").agentState == .idle)
    }

    @Test func usesTheAnswerToItsQuestion() async throws {
        let id = FakeAgentSource.routeThread
        try await agent.answerQuestion(
            projectId: "travel-vlog", threadId: id, requestId: "q-2", answers: ["q1": ["Illustrated"]])
        try await waitUntilIdle("travel-vlog", id)
        #expect(try await lastMessage("travel-vlog", id)?.contains("**Illustrated**") == true)
        #expect(try await project("travel-vlog").agentState == .idle)
    }

    @Test func aCardsMessageIsAnsweredToo() async throws {
        let id = FakeAgentSource.styleThread
        try await agent.respondSurface(
            projectId: "launch-teaser", threadId: id,
            answer: AgentSurfaceAnswer(
                toolCallId: "call-style", surfaceId: "title-card-style", surfaceTurnId: "t-style-1", optionId: "bold",
                prompt: "Use the bold look."))
        try await waitUntilIdle("launch-teaser", id)
        #expect(try await completedTurns("launch-teaser", id) == 2)
    }

    @Test func aCardsMessageSentDuringATurnStartsTheNextOne() async throws {
        let agent = DemoDesktop.makeStatus(pace: .milliseconds(20)).agent
        let id = FakeAgentSource.styleThread
        #expect(try await agent.send(projectId: "launch-teaser", threadId: id, text: "one", frame: nil).turnId != nil)
        try await agent.respondSurface(
            projectId: "launch-teaser", threadId: id,
            answer: AgentSurfaceAnswer(
                toolCallId: "call-style", surfaceId: "title-card-style", surfaceTurnId: "t-style-1", optionId: "bold",
                prompt: "Use the bold look."))
        try await eventually("both turns to end") {
            let events = try? await agent.history(
                projectId: "launch-teaser", threadId: id, before: nil, maxTurns: 10).events
            // The sample's own turn, then the two.
            return events?.count { if case .turnCompleted = $0.event { true } else { false } } == 3
        }
    }

    @Test func readingAThreadMarksItAsRead() async throws {
        let id = FakeAgentSource.gradeThread
        #expect(try await thread("launch-teaser", id).isUnread)
        _ = await agent.subscribe(projectId: "launch-teaser", threadId: id)
        #expect(try await !thread("launch-teaser", id).isUnread)
        #expect(try await project("launch-teaser").unreadThreadCount == 0)
    }

    // MARK: Projects and exports

    @Test func aNewProjectOpensAndPlays() async throws {
        let created = try await status.projects.createProject(templateId: "builtin:portrait-short", name: "Short")
        let opened = try await agent.openProject(id: created.id)
        #expect(opened.project.name == "Short")
        for scene in opened.scenes {
            #expect(try await status.preview.state(projectId: created.id, scene: scene.path).scene == scene.path)
        }

        let cloned = try await status.projects.openHostedRepository(id: "hosted-cloud-short").project
        #expect(try await agent.openProject(id: cloned.id).project.name == "Cloud Short")
    }

    /// Exports a project and checks the video as Photos or a player would read it. Drawing it takes long on a busy
    /// machine, so the download is awaited rather than polled for.
    @Test(.serialized, arguments: [
        ("launch-teaser", CGSize(width: 1280, height: 720)), ("podcast-ep12", CGSize(width: 720, height: 1280)),
    ])
    func exportsAVideoThatPlays(_ projectId: String, size: CGSize) async throws {
        let agent = agent
        let id = try await agent.startExport(projectId: projectId, scene: nil).exportId
        try await eventually("the export to end") { (try? await agent.exportStatus(exportId: id))?.state == .completed }
        let export = try await agent.exportStatus(exportId: id)
        #expect(export.completedFrames == export.totalFrames)
        #expect(export.fileName == "\(try await project(projectId).name).mp4")

        let file = FileManager.default.temporaryDirectory.appending(path: "demo-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await agent.downloadExport(offerId: try #require(export.offerId), to: file)
        let asset = AVURLAsset(url: file)
        #expect(try await asset.load(.isPlayable))
        #expect(try await abs(asset.load(.duration).seconds - 3) < 0.1)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == size)
    }

    @Test func aCancelledExportStaysCancelled() async throws {
        let agent = DemoDesktop.makeStatus(pace: .milliseconds(80)).agent
        let export = try await agent.startExport(projectId: "launch-teaser", scene: nil)
        #expect(try await agent.exportStatus(exportId: export.exportId).totalFrames == export.totalFrames)
        #expect(try await agent.cancelExport(exportId: export.exportId).state == .cancelled)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await agent.exportStatus(exportId: export.exportId).state == .cancelled)
    }
}

/// What App Review asks of the app besides the demo.
struct ReviewRequirementTests {
    @Test func linksToTheAccountsPagesOnBeutlWeb() {
        #expect(BeutlServer.production.privacyPolicyPage.absoluteString == "https://beutl.beditor.net/docs/privacy")
        #expect(BeutlServer.production.accountDeletionPage.absoluteString
            == "https://beutl.beditor.net/dashboard/account/personal-data")
    }

    /// App Store Connect wants a reason for each of these APIs the app calls.
    @Test func thePrivacyManifestIsInTheAppAndGivesReasons() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let types = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let reasons = Dictionary(uniqueKeysWithValues: types.map {
            ($0["NSPrivacyAccessedAPIType"] as? String ?? "", $0["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? [])
        })
        #expect(reasons == [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
        ])
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
    }
}
