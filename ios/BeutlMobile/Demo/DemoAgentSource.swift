import Foundation

/// The demo's agent. It keeps its threads in a ``FakeAgentSource``, which only records what the phone does, and plays
/// the desktop's part itself: it answers messages, goes on after an approval or an answer, and exports a real video.
///
/// Its answer to a message says that this is a demo, so that nobody takes it for an agent's work.
actor DemoAgentSource: AgentSource {
    private struct ThreadKey: Hashable {
        let projectId: String
        let threadId: String
    }

    /// One step of a turn: the events it adds.
    private typealias Step = @Sendable (FakeTurn) -> Void

    private let threads: FakeAgentSource
    private let projects: FakeProjectListSource
    private let preview: FakePreviewSource
    private let pace: Duration
    /// The turns the demo plays now.
    private var turns: [ThreadKey: (id: UUID, task: Task<Void, Never>)] = [:]
    /// Messages sent during a turn, which start one each when it ends.
    private var queued: [ThreadKey: [String]] = [:]
    /// The project of each export.
    private var exports: [String: String] = [:]

    init(threads: FakeAgentSource, projects: FakeProjectListSource, preview: FakePreviewSource, pace: Duration) {
        self.threads = threads
        self.projects = projects
        self.preview = preview
        self.pace = pace
    }

    // MARK: Threads

    func openProject(id: String) async throws -> RemoteProjectOpened { try await threads.openProject(id: id) }
    func closeProject(id: String) async { await threads.closeProject(id: id) }

    func listThreads(projectId: String) async throws -> [RemoteThreadSummary] {
        try await threads.listThreads(projectId: projectId)
    }

    func history(projectId: String, threadId: String, before: Int?, maxTurns: Int?) async throws
        -> RemoteThreadHistory
    {
        try await threads.history(projectId: projectId, threadId: threadId, before: before, maxTurns: maxTurns)
    }

    /// Reading a thread also marks it as read.
    func subscribe(projectId: String, threadId: String) async -> AsyncStream<AgentThreadUpdate> {
        let updates = await threads.subscribe(projectId: projectId, threadId: threadId)
        await threads.updateSummary(projectId: projectId, threadId: threadId) { $0.isUnread = false }
        await listProject(projectId)
        return updates
    }

    func toolOutput(projectId: String, threadId: String, toolCallId: String) async throws -> RemoteToolOutput {
        try await threads.toolOutput(projectId: projectId, threadId: threadId, toolCallId: toolCallId)
    }

    func threadListChanges(projectId: String) async -> AsyncStream<Void> {
        await threads.threadListChanges(projectId: projectId)
    }

    func providers() async throws -> RemoteAgentProviders { try await threads.providers() }

    func createThread(projectId: String, providerId: String, model: String?, reasoningEffort: String?) async throws
        -> String
    {
        let id = try await threads.createThread(
            projectId: projectId, providerId: providerId, model: model, reasoningEffort: reasoningEffort)
        await listProject(projectId)
        return id
    }

    // MARK: Turns

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?) async throws
        -> RemoteThreadSent
    {
        try await send(projectId: projectId, threadId: threadId, text: text, frame: frame, files: nil)
    }

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?,
              files: [RemoteThreadFileAttachment]?) async throws -> RemoteThreadSent
    {
        let key = ThreadKey(projectId: projectId, threadId: threadId)
        let sent = try await threads.send(
            projectId: projectId, threadId: threadId, text: text, frame: frame, files: files)
        // A new thread is named after its first message.
        await threads.updateSummary(projectId: projectId, threadId: threadId) { summary in
            guard summary.title.isEmpty else { return }
            summary.title = String((text.split(whereSeparator: \.isNewline).first ?? "").prefix(60))
        }
        if let turnId = sent.turnId {
            await play(await reply(in: projectId), turnId: turnId, in: key)
        } else {
            queued[key, default: []].append(text)
            // The turn it waited for can have ended meanwhile.
            await startQueued(key)
        }
        return sent
    }

    func cancelTurn(projectId: String, threadId: String) async throws {
        let key = ThreadKey(projectId: projectId, threadId: threadId)
        turns.removeValue(forKey: key)?.task.cancel()
        try await threads.cancelTurn(projectId: projectId, threadId: threadId)
        await showState(key)
        await startQueued(key)
    }

    func respondPermission(projectId: String, threadId: String, requestId: String,
                           decision: RemotePermissionDecision) async throws
    {
        try await threads.respondPermission(
            projectId: projectId, threadId: threadId, requestId: requestId, decision: decision)
        await goOn(
            with: decision.rawValue.hasPrefix("allow") ? Self.checkTitleCard : Self.skipTitleCardCheck,
            in: ThreadKey(projectId: projectId, threadId: threadId))
    }

    func answerQuestion(projectId: String, threadId: String, requestId: String, answers: [String: [String]])
        async throws
    {
        try await threads.answerQuestion(
            projectId: projectId, threadId: threadId, requestId: requestId, answers: answers)
        let answer = answers.values.flatMap(\.self).joined(separator: ", ")
        await goOn(with: Self.drawRoute(style: answer), in: ThreadKey(projectId: projectId, threadId: threadId))
    }

    func respondSurface(projectId: String, threadId: String, answer: AgentSurfaceAnswer) async throws {
        // A card's choice can come with a message, which waits for a running turn as any other message does.
        var choice = answer
        choice.prompt = nil
        if let prompt = answer.prompt, !prompt.isEmpty {
            _ = try await send(projectId: projectId, threadId: threadId, text: prompt, frame: nil)
            guard choice.optionId != nil || choice.formValues != nil || choice.formSkipped == true else { return }
        }
        try await threads.respondSurface(projectId: projectId, threadId: threadId, answer: choice)
    }

    /// Plays the rest of the turn that waited for the user.
    private func goOn(with steps: [Step], in key: ThreadKey) async {
        guard let turnId = await threads.latestTurnId(projectId: key.projectId, threadId: key.threadId) else { return }
        await play(steps, turnId: turnId, in: key)
    }

    private func play(_ steps: [Step], turnId: String, in key: ThreadKey) async {
        let id = UUID()
        let pace = pace
        let task = Task { [weak self] in
            for step in steps {
                guard (try? await Task.sleep(for: pace)) != nil else { return }
                await self?.take(step, turnId: turnId, in: key)
            }
            await self?.turnEnded(id, in: key)
        }
        turns[key] = (id, task)
        await showState(key)
    }

    private func take(_ step: Step, turnId: String, in key: ThreadKey) async {
        guard !Task.isCancelled else { return }
        let turn = FakeTurn(threadId: key.threadId, turnId: turnId, at: .now)
        step(turn)
        await threads.send(turn.events, projectId: key.projectId, threadId: key.threadId)
    }

    private func turnEnded(_ id: UUID, in key: ThreadKey) async {
        guard turns[key]?.id == id else { return }
        turns[key] = nil
        await showState(key)
        await startQueued(key)
    }

    private func startQueued(_ key: ThreadKey) async {
        guard turns[key] == nil, let text = queued[key]?.first else { return }
        queued[key]?.removeFirst()
        let sent = try? await threads.send(projectId: key.projectId, threadId: key.threadId, text: text, frame: nil)
        if let turnId = sent?.turnId {
            await play(await reply(in: key.projectId), turnId: turnId, in: key)
        } else {
            // Its turn still runs, such as one that waits for an approval.
            queued[key, default: []].insert(text, at: 0)
        }
    }

    /// Shows in the lists of threads and projects whether the agent works.
    private func showState(_ key: ThreadKey) async {
        let state: RemoteAgentState = turns[key] == nil ? .idle : .working
        let now = Date.now.formatted(.iso8601)
        await threads.updateSummary(projectId: key.projectId, threadId: key.threadId) { summary in
            summary.state = state
            summary.updatedAt = now
            summary.lastActivityAt = now
        }
        await listProject(key.projectId)
    }

    /// Brings the project's entry in the project list up to date with its threads.
    private func listProject(_ projectId: String) async {
        guard let project = await projects.projects.first(where: { $0.id == projectId }),
              let summaries = try? await threads.listThreads(projectId: projectId) else { return }
        let counted = project.counting(summaries)
        if counted != project { await projects.send(changed: [counted]) }
    }

    // MARK: Materials and exports

    /// The file stays on the phone: only its name goes into the message.
    func importMaterial(projectId: String, fileURL: URL, name: String?) async throws -> RemoteMaterial {
        try await threads.importMaterial(projectId: projectId, fileURL: fileURL, name: name)
    }

    func startExport(projectId: String, scene: String?) async throws -> RemoteExport {
        await threads.holdExports()
        var export = try await threads.startExport(projectId: projectId, scene: scene)
        export.totalFrames = DemoVideo.frameCount
        await threads.report(export)
        exports[export.exportId] = projectId
        let name = await projects.projects.first { $0.id == projectId }?.name ?? "Beutl"
        let started = export
        let step = pace / 4
        Task { [threads] in
            var export = started
            while export.completedFrames < export.totalFrames {
                guard (try? await Task.sleep(for: step)) != nil else { return }
                export.completedFrames = min(export.completedFrames + 7, export.totalFrames)
                await threads.report(export)
            }
            export.state = .completed
            export.fileName = "\(name).mp4"
            export.mediaType = "video/mp4"
            export.offerId = export.exportId
            await threads.report(export)
        }
        return started
    }

    func exportStatus(exportId: String) async throws -> RemoteExport {
        try await threads.exportStatus(exportId: exportId)
    }

    func cancelExport(exportId: String) async throws -> RemoteExport {
        try await threads.cancelExport(exportId: exportId)
    }

    func exportChanges() async -> AsyncStream<RemoteExport> { await threads.exportChanges() }

    /// Draws the video here, from the picture the preview shows.
    func downloadExport(offerId: String, to destination: URL) async throws -> URL {
        guard let projectId = exports[offerId] else {
            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The export is not available.")
        }
        let scene = await projects.projects.first { $0.id == projectId }?.scene
        try await DemoVideo.write(
            to: destination, picture: preview.picture(for: projectId), width: scene?.width ?? 1920,
            height: scene?.height ?? 1080)
        return destination
    }

    // MARK: What the agent does

    /// The answer to any message: what a turn looks like, and that this one did nothing.
    private func reply(in projectId: String) async -> [Step] {
        let project = await projects.projects.first { $0.id == projectId }
        let size = project?.scene.map { "\($0.width)×\($0.height)" } ?? "1920×1080"
        // Short enough to stay in sight above the keyboard.
        let parts = [
            String(localized: "This is the demo, so no agent read your message and nothing was changed.\n\n"),
            String(localized: "With Beutl on your desktop, the agent you chose there works on the project while you watch, and waits here for your **approvals and answers**.\n\n"),
            String(localized: "To use it with your own projects, leave the demo and sign in."),
        ]
        return [
            { $0.reasoning("The demo looks at the scene, as an agent does first.") },
            { $0.toolStarted("\($0.turnId)-scene", "mcp__beutl__get_scene", input: .object(["scene": "Main"])) },
            { $0.toolCompleted("\($0.turnId)-scene", output: "Scene \"Main\" · \(size)") },
            { $0.delta(parts[0], message: "\($0.turnId)-reply") },
            { $0.delta(parts[1], message: "\($0.turnId)-reply") },
            { $0.message(parts.joined(), id: "\($0.turnId)-reply").completed(durationMs: nil) },
        ]
    }

    /// The "Launch Teaser" thread after its frame may be rendered.
    private static let checkTitleCard: [Step] = [
        { $0.toolCompleted("call-4", output: "Added TextBlock \"Features\" at 0:14") },
        {
            $0.toolStarted("call-check", "mcp__beutl__export_frame",
                           input: .object(["scene": "Main", "time": .string("00:00:14.00")]))
        },
        {
            $0.toolCompleted("call-check", outputs: [
                RemoteToolOutputPart(type: "image", mimeType: "image/png", data: FakeAgentSource.sampleFramePNG),
                RemoteToolOutputPart(type: "text", text: "Rendered frame 0:00:14.00"),
            ])
        },
        { placeTitleCards($0, checked: "completed") },
        {
            $0.message("""
                The title cards are in place at all four sections, **1.6 s** each with a 6-frame fade.

                I checked the frame at `0:14`: the type is sharp and stays clear of the logo.
                """, id: "m-cards").completed(durationMs: nil)
        },
    ]

    /// The same thread after the frame was refused.
    private static let skipTitleCardCheck: [Step] = [
        { $0.toolCompleted("call-4", output: "Added TextBlock \"Features\" at 0:14") },
        { placeTitleCards($0, checked: "pending") },
        {
            $0.message("""
                The title cards are in place at all four sections, **1.6 s** each with a 6-frame fade.

                I did not render a frame, so please look at the type at `0:14` yourself.
                """, id: "m-cards").completed(durationMs: nil)
        },
    ]

    private static func placeTitleCards(_ turn: FakeTurn, checked: String) {
        turn.plan([
            ("Find where each section starts", "completed"),
            ("Build a title card from the brand preset", "completed"),
            ("Place a card at each of the 4 sections", "completed"),
            ("Export a frame to check the type", checked),
        ])
        .tool("call-cards", "mcp__beutl__apply_edit", input: .object(["operations": .integer(3)]),
              output: "Added 3 title cards: Intro 0:00, Pricing 0:41, Outro 1:09")
    }

    /// The "Kyoto Travel Vlog" thread after its question about the map was answered.
    private static func drawRoute(style: String) -> [Step] {
        [
            {
                $0.toolStarted("call-route", "mcp__beutl__add_element",
                               input: .object(["type": "Path", "style": .string(style)]))
            },
            { $0.toolCompleted("call-route", output: "Added \"Temple Route\" at 3:04, 4 s") },
            {
                $0.message("""
                    The route is on the timeline at `3:04`, in the style you chose: **\(style)**.

                    It draws from Kinkaku-ji past Ryoan-ji to Arashiyama in 4 seconds.
                    """, id: "m-route").completed(durationMs: nil)
            },
        ]
    }
}
