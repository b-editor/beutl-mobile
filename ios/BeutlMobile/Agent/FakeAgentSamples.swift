import Foundation

/// Builds the events of one turn of a made-up thread, timestamped a second apart.
final class FakeTurn {
    let threadId: String
    let turnId: String
    private(set) var events: [AgentTimelineEvent] = []
    private var time: Date

    init(threadId: String, turnId: String, at time: Date) {
        self.threadId = threadId
        self.turnId = turnId
        self.time = time
    }

    private func stamp() -> String {
        defer { time.addTimeInterval(1) }
        return time.formatted(.iso8601)
    }

    @discardableResult
    func user(_ text: String) -> Self {
        events.append(.userMessage(AgentUserMessage(text: text, threadId: threadId, turnId: turnId, timestamp: stamp())))
        events.append(.turnStarted(AgentTurnStarted(threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func reasoning(_ text: String) -> Self {
        events.append(.reasoningDelta(AgentReasoningDelta(text: text, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func delta(_ text: String, message: String? = nil) -> Self {
        events.append(.assistantTextDelta(AgentAssistantTextDelta(
            text: text, messageId: message, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func message(_ text: String, id: String? = nil) -> Self {
        events.append(.assistantMessageCompleted(AgentAssistantMessageCompleted(
            text: text, messageId: id, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func toolStarted(_ id: String, _ name: String, input: JSONValue? = nil) -> Self {
        events.append(.turnPhaseChanged(AgentTurnPhaseChanged(
            phase: "runningTool", toolName: name, threadId: threadId, turnId: turnId, timestamp: stamp())))
        events.append(.toolCallStarted(AgentToolCallStarted(
            toolCallId: id, toolName: name, mcpServerName: name.hasPrefix("mcp__") ? "beutl" : nil, input: input,
            threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func toolUpdated(_ id: String, _ message: String) -> Self {
        events.append(.toolCallUpdated(AgentToolCallUpdated(
            toolCallId: id, status: "running", message: message, threadId: threadId, turnId: turnId,
            timestamp: stamp())))
        return self
    }

    @discardableResult
    func toolCompleted(_ id: String, output: String, status: String = "completed") -> Self {
        toolCompleted(id, outputs: [RemoteToolOutputPart(type: "text", text: output)], status: status)
    }

    @discardableResult
    func toolCompleted(_ id: String, outputs: [RemoteToolOutputPart], status: String = "completed") -> Self {
        events.append(.toolCallCompleted(AgentToolCallCompleted(
            toolCallId: id, status: status, outputs: outputs,
            threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func tool(_ id: String, _ name: String, input: JSONValue? = nil, output: String) -> Self {
        toolStarted(id, name, input: input)
        return toolCompleted(id, output: output)
    }

    @discardableResult
    func plan(_ steps: [(String, String)], explanation: String? = nil) -> Self {
        events.append(.planUpdated(AgentPlanUpdated(
            steps: steps.map { AgentPlanUpdatedStep(text: $0.0, status: $0.1) }, explanation: explanation,
            threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func permission(_ requestId: String, tool: String, description: String? = nil) -> Self {
        let options = [
            AgentPermissionRequestedRequestOption(decision: "allowOnce", label: "Allow once"),
            AgentPermissionRequestedRequestOption(decision: "allowAlways", label: "Always allow"),
            AgentPermissionRequestedRequestOption(decision: "rejectOnce", label: "Deny"),
        ]
        events.append(.permissionRequested(AgentPermissionRequested(
            request: AgentPermissionRequestedRequest(
                requestId: requestId, threadId: threadId, turnId: turnId, toolName: tool,
                mcpServerName: tool.hasPrefix("mcp__") ? "beutl" : nil, description: description, options: options),
            threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func permissionResolved(_ requestId: String, decision: String) -> Self {
        events.append(.permissionResolved(AgentPermissionResolved(
            requestId: requestId, decision: decision, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func question(_ requestId: String, _ text: String, header: String? = nil, options: [String]) -> Self {
        events.append(.userQuestionRequested(AgentUserQuestionRequested(
            request: AgentUserQuestionRequestedRequest(
                requestId: requestId, threadId: threadId, turnId: turnId,
                questions: [AgentUserQuestionRequestedRequestQuestion(
                    id: "q1", text: text, options: options.map { AgentUserQuestionRequestedRequestQuestionOption(label: $0) },
                    header: header)]),
            threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func questionResolved(_ requestId: String, answered: Bool = true) -> Self {
        events.append(.userQuestionResolved(AgentUserQuestionResolved(
            requestId: requestId, answered: answered, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func completed(durationMs: ProtocolInteger? = 42_000) -> Self {
        events.append(.turnCompleted(AgentTurnCompleted(
            durationMs: durationMs, model: nil, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }

    @discardableResult
    func failed(_ error: String) -> Self {
        events.append(.turnFailed(AgentTurnFailed(error: error, threadId: threadId, turnId: turnId, timestamp: stamp())))
        return self
    }
}

extension FakeAgentSource {
    static let introThread = "7d1c2b0e-4f7a-4a43-9b3e-1f2d3c4b5a61"
    static let gradeThread = "a3e9f1d2-6b7c-4d8e-9f0a-1b2c3d4e5f62"
    static let musicThread = "c5b4a392-8d7e-4f6a-8b9c-0d1e2f3a4b63"
    static let routeThread = "e1f2a3b4-c5d6-4e7f-8a9b-0c1d2e3f4a64"
    static let logoThread = "f7e6d5c4-b3a2-4910-8f7e-6d5c4b3a2965"
    static let styleThread = "b2d4c6e8-1a3b-4c5d-9e7f-8a0b1c2d3e75"
    static let formThread = "e6a8c0d2-4f5a-4b6c-8d7e-9f0a1b2c3d77"
    static let reviewThread = "d4f6e8a0-3c5d-4e7f-9a1b-2c3d4e5f6a76"
    static let compareThread = "f8b0d2e4-6a7c-4e8f-9a0b-1c2d3e4f5a78"

    private static let styleCardJSON = #"""
    {"isSuccess":true,"value":{"uiVersion":1,"surface":{"surfaceId":"title-card-style","title":"Title card style","version":1,"badge":"Step 1 of 2","subtitle":"Pick the look for the intro title card.","body":{"kind":"stack","orientation":"vertical","spacing":12,"children":[{"kind":"metrics","items":[{"label":"Duration","value":"1.6 s","detail":"4 sections"},{"label":"Sections","value":"4","detail":"Intro · Features · Pricing · Outro"},{"label":"Font","value":"Inter Display","detail":"Brand preset"}]},{"kind":"text","text":"Choose the look","tone":"heading"},{"kind":"optionGallery","options":[{"id":"bold","title":"Bold centered","image":"/Users/studio/Project/renders/title-bold.png","detail":"Inter Display Black, 96 pt, centered over the logo.","badge":"Recommended","action":{"type":"sendPrompt","label":"Apply","prompt":"Use the bold centered title card."}},{"id":"lower","title":"Lower third","image":"renders/title-lower.png","detail":"Left aligned with a 2 px underline and room for a kicker."},{"id":"split","title":"Split reveal","image":"renders/title-split.png","detail":"The title slides in from both sides behind the logo.","action":{"type":"sendPrompt","label":"Apply","prompt":"Use the split reveal and keep the title card under 1.5 s."}}]}]},"actions":[{"type":"navigate","label":"Open scene","uri":"beutl://scene/main","primary":false},{"type":"copy","label":"Copy timing","text":"{\"duration\":1.6,\"sections\":4}","primary":false},{"type":"sendPrompt","label":"Use this style","prompt":"Use the bold centered title card with the current settings.","primary":true}]}}}
    """#

    private static let formCardJSON = #"""
    {"isSuccess":true,"value":{"uiVersion":1,"surface":{"surfaceId":"title-card-details","title":"Title card details","version":1,"badge":"Step 2 of 2","subtitle":"Tune the timing, colors and type for the title card.","body":{"kind":"stack","orientation":"vertical","spacing":12,"children":[{"kind":"form","submitLabel":"Apply","skipLabel":"Skip","fields":[{"type":"color","id":"accent","label":"Accent color","default":"#FF2563EB"},{"type":"palette","id":"brand","label":"Brand palette","default":["#FFEAEBED","#FF2563EB","#FF0E0E0F"],"maxColors":5,"help":"Up to five colors for the card and underline."},{"type":"duration","id":"fade","label":"Fade length","default":0.5,"min":0,"max":5,"help":"Type 0.5s, 15f or 00:00:00:15."},{"type":"font","id":"font","label":"Font","options":["Inter Display","Noto Sans JP","Helvetica Neue"],"default":"Inter Display"},{"type":"toggle","id":"shadow","label":"Drop shadow","default":true,"help":"A soft shadow keeps the title readable over bright frames."},{"type":"text","id":"kicker","label":"Kicker","default":"Beutl 2.0","placeholder":"Small line above the title","maxLength":80},{"type":"number","id":"size","label":"Title size","min":40,"max":120,"step":2,"unit":"pt","default":72},{"type":"choice","id":"timing","label":"Timing","required":true,"options":[{"id":"1.2","label":"1.2 s","detail":"Snappy"},{"id":"1.6","label":"1.6 s","detail":"Balanced"},{"id":"2.0","label":"2.0 s","detail":"Relaxed"}],"default":"1.6","help":"How long the title stays on screen."}]}]},"actions":[{"type":"sendPrompt","label":"Apply details","prompt":"Apply these title card details.","primary":true}]}}}
    """#

    private static let reviewCardJSON = #"""
    {"isSuccess":true,"value":{"uiVersion":1,"surface":{"surfaceId":"grade-review","title":"Match the B-roll grade","version":1,"badge":"Review","subtitle":"Compare the look and fine-tune the fade.","body":{"kind":"stack","orientation":"vertical","spacing":12,"children":[{"kind":"easing","preset":"CubicEaseOut","label":"Title fade · easing","target":{"objectId":"7f1c34a2-5e6f-4a70-8b9c-1d2e3f4a5b6c","propertyName":"Opacity","elementId":"2b3c4d5e-6f70-4a81-9b2c-3d4e5f6a7b8c","sceneId":"1a2b3c4d-5e6f-4a70-8b9c-0d1e2f3a4b5c","keyFrameIndex":0,"keyTimeSeconds":0.5}},{"kind":"propertyEditor","targets":[{"objectId":"8f1c34a2-5e6f-4a70-8b9c-1d2e3f4a5b6c","propertyName":"Exposure","label":"Exposure"},{"objectId":"8f1c34a2-5e6f-4a70-8b9c-1d2e3f4a5b6c","propertyName":"Saturation","label":"Saturation"}]},{"kind":"tool","toolId":"color_scopes","label":"Scopes"},{"kind":"callout","severity":"success","message":"The grade now matches the interview lighting."}]},"actions":[{"type":"sendPrompt","label":"Regenerate the grade","prompt":"Regenerate the grade and compare it again.","primary":true}]}}}
    """#

    private static let compareCardJSON = #"""
    {"isSuccess":true,"value":{"uiVersion":1,"surface":{"surfaceId":"title-card-compare","title":"Compare the title card looks","version":1,"badge":"Review","subtitle":"Before and after for the intro title card.","body":{"kind":"stack","orientation":"vertical","spacing":12,"children":[{"kind":"compare","mode":"split","before":{"image":"renders/title-before.png","label":"Before"},"after":{"image":"renders/title-after.png","label":"After"}},{"kind":"actionList","items":[{"title":"Render a preview frame","detail":"Export the title card at 00:00:14.00 to check the type.","badge":"PNG","action":{"type":"sendPrompt","label":"Render","prompt":"Render a preview frame of the title card at 00:00:14.00."}}]}]},"actions":[{"type":"navigate","label":"Open scene","uri":"beutl://scene/main","primary":false},{"type":"sendPrompt","label":"Use the bold centered style","prompt":"Use the bold centered title card style.","primary":true}]}}}
    """#

    /// Providers as a desktop with Claude Code and Codex set up lists them.
    static let sampleProviders = RemoteAgentProviders(
        providers: [
            RemoteAgentProvider(id: "claude", name: "Claude Code", isAvailable: true, models: [
                RemoteAgentModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", reasoningEfforts: ["low", "medium", "high"],
                                 defaultReasoningEffort: "high", isDefault: true),
                RemoteAgentModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5",
                                 reasoningEfforts: ["low", "medium", "high"], defaultReasoningEffort: "medium"),
                RemoteAgentModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", reasoningEfforts: []),
            ]),
            RemoteAgentProvider(id: "codex", name: "Codex", isAvailable: true, models: [
                RemoteAgentModel(id: "gpt-6.2", name: "GPT-6.2", reasoningEfforts: ["low", "medium", "high", "xhigh"],
                                 defaultReasoningEffort: "medium", isDefault: true),
            ]),
        ],
        defaultProviderId: "claude", defaultPermissionMode: .supervised)

    /// A small title-card still the fake `export_frame` call returns, for the tool detail's image output.
    static let sampleFramePNG = [
        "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",
        "TkSuQmCC",
    ].joined()

    /// The sample projects with ``sampleThreads(now:)``.
    static func sample(now: Date = .now, historyDelay: Duration = .zero, maxPageEvents: Int = .max) -> FakeAgentSource {
        FakeAgentSource(
            projects: FakeProjectListSource.sampleProjects(now: now), threads: sampleThreads(now: now),
            historyDelay: historyDelay, maxPageEvents: maxPageEvents)
    }

    /// Threads like the ones a desktop's agents leave, for the projects of ``FakeProjectListSource/sampleProjects(now:)``.
    static func sampleThreads(now: Date = .now) -> [String: [Thread]] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func iso(_ date: Date) -> String { date.formatted(.iso8601) }

        // Launch Teaser: a turn that ended, then one that waits for a permission.
        let first = FakeTurn(threadId: introThread, turnId: "t-intro-1", at: ago(14))
        first.user("Trim the dead air at the start and make the intro snappier.")
            .reasoning("The first 1.8 s are black with room tone. The logo reveal starts at 00:00:01.92, so the cut "
                + "should land a few frames before it.")
            .tool("call-1", "mcp__beutl__get_scene", input: .object(["scene": "Main"]),
                  output: "Scene \"Main\" · 1920×1080 · 30 fps · 38 elements on 9 layers")
            .tool("call-2", "mcp__beutl__apply_edit", input: .object(["operations": .integer(6)]),
                  output: "Trimmed 2 clips, moved 4 elements 1.8 s earlier")
            .message("""
                I trimmed **1.8 s** of silence from the start:

                - Removed the black frames before the logo reveal
                - Moved the music and the logo 1.8 s earlier so they stay in sync
                - Shortened the first crossfade from 24 to 12 frames

                The intro now opens on the logo at `00:00:00.12`.
                """, id: "m-1")
            .completed()

        let second = FakeTurn(threadId: introThread, turnId: "t-intro-2", at: ago(3))
        second.user("Now add title cards for each section. Use the brand font and keep each one under 2 seconds.")
            .plan([
                ("Find where each section starts", "completed"),
                ("Build a title card from the brand preset", "inProgress"),
                ("Place a card at each of the 4 sections", "pending"),
                ("Export a frame to check the type", "pending"),
            ])
            .tool("call-3", "mcp__beutl__find_elements", input: .object(["kind": "marker"]),
                  output: "4 markers: Intro 0:00, Features 0:14, Pricing 0:41, Outro 1:09")
            .delta("I found four sections. I'm building the card from your **Inter Display** preset, ", message: "m-2")
            .delta("1.6 s each with a 6-frame fade.", message: "m-2")
            .toolStarted("call-4", "mcp__beutl__add_element", input: .object(["type": "TextBlock"]))
            .toolUpdated("call-4", "Adding TextBlock \"Features\" at 0:14")
            .permission("perm-1", tool: "mcp__beutl__export_frame",
                        description: "Render frame 0:14 of Main to a PNG to check the title card")

        // Color grade: an idle thread with an unread reply.
        let grade = FakeTurn(threadId: gradeThread, turnId: "t-grade-1", at: ago(52))
        grade.user("The B-roll looks flat next to the interview. Can you match it?")
            .tool("call-5", "mcp__beutl__get_effects", output: "3 clips on layer 4 have no color effects")
            .toolStarted("call-grade-frame", "mcp__beutl__export_frame",
                         input: .object(["scene": "Main", "time": .string("00:00:12.00")]))
            .toolCompleted("call-grade-frame", outputs: [
                RemoteToolOutputPart(type: "image", mimeType: "image/png", data: sampleFramePNG),
                RemoteToolOutputPart(type: "text", text: "Rendered frame 0:00:12.00 to output/graded-frame.png"),
            ])
            .message("""
                I added a **Color Grading** effect to the three B-roll clips and matched them to the interview:

                1. Lift `-0.03`, gain `+0.06` for more contrast
                2. Saturation `1.12`
                3. A slight warm tint in the highlights

                ```text
                Exposure  +0.15
                Contrast  +12
                Temp      +280 K
                ```
                """, id: "m-3")
            .completed()

        // Music: answered a question, then failed.
        let music = FakeTurn(threadId: musicThread, turnId: "t-music-1", at: ago(60 * 5))
        music.user("Pick music for the outro.")
            .question("q-1", "Which mood should the outro have?", header: "Mood",
                      options: ["Upbeat", "Calm", "Cinematic"])
            .questionResolved("q-1")
            .tool("call-6", "WebSearch", output: "Found 12 royalty-free cinematic tracks")
            .message("""
                Here are three cinematic tracks that fit 18 seconds:

                | Track | Mood | Length |
                | --- | --- | ---: |
                | Paper Lanterns | Calm | 0:18 |
                | First Light | Upbeat | 0:18 |
                | End Credits | Cinematic | 0:18 |

                - [x] Found three tracks that fit 18 seconds
                - [ ] Pick the outro track
                - [ ] Place it on the timeline
                """)
            .completed()

        // Kyoto Travel Vlog: a question waiting for the user.
        let route = FakeTurn(threadId: routeThread, turnId: "t-route-1", at: ago(40))
        route.user("Add a map animation of the route between the temples.")
            .message("I can draw the route between Kinkaku-ji, Ryoan-ji and Arashiyama.", id: "m-5")
            .question("q-2", "Which map style should the animation use?", header: "Map style",
                      options: ["Satellite", "Illustrated", "Minimal line"])

        // Generative UI: style gallery, details form, compare card and review card with easing and live editors.
        let style = FakeTurn(threadId: styleThread, turnId: "t-style-1", at: ago(21))
        style.user("Give me title card options for the intro.")
            .tool("call-style", "mcp__beutl__present_ui", input: .object(["intent": .string("title card")]),
                  output: styleCardJSON)
            .message("Here is a style card for the intro. Pick a look and tune the details in the next card.")
            .completed()

        let form = FakeTurn(threadId: formThread, turnId: "t-form-1", at: ago(23))
        form.user("Let me tune the timing, colors and type for the title card.")
            .tool("call-form", "mcp__beutl__present_ui", output: formCardJSON)
            .message("Adjust the details and submit them; I will apply the card to all four sections.")
            .completed()

        let review = FakeTurn(threadId: reviewThread, turnId: "t-review-1", at: ago(17))
        review.user("Match the B-roll to the interview and check the title fade easing.")
            .tool("call-review", "mcp__beutl__present_ui", output: reviewCardJSON)
            .message("The easing is a curve snapshot; the live editors stay on the desktop.")
            .completed()

        let compare = FakeTurn(threadId: compareThread, turnId: "t-compare-1", at: ago(19))
        compare.user("Show me the title card before and after the change.")
            .tool("call-compare", "mcp__beutl__present_ui", output: compareCardJSON)
            .message("The compare shows the new title card. Render a preview frame to check the type.")
            .completed()

        // Title Animation Tests: a long thread of tall Japanese replies, more turns than one page holds.
        let logo = (0..<14).flatMap { index in
            let turn = FakeTurn(threadId: logoThread, turnId: "t-logo-\(index)", at: ago(Double(60 * 3 - index * 10)))
            turn.user(index.isMultiple(of: 2)
                ? "ロゴの描き出しをもう少し速くして、\(index + 1) 回目の書き出しをお願いします。"
                : "AI っぽさを減らして、線の太さを揃えてください。")
                .tool("call-logo-\(index)", "mcp__beutl__apply_edit", input: .object(["operations": .integer(3)]),
                      output: "Updated 3 elements")
                .tool("call-logo-export-\(index)", "mcp__beutl__export_video",
                      input: .object(["path": .string("output/Project1-beutl-new-logo-v\(index + 1).mp4")]),
                      output: "Exported 4.2 s")
                .message("""
                    \(index + 1) 回目の調整が終わりました。変更点は次のとおりです。

                    - 線の描き出しを **1.4 秒** から **1.0 秒** に短くしました。
                    - `Beutl ロゴ変更-描き出し比較.mp4`: 線の描き出しを、1.4 秒版と 1.0 秒版で左右に並べた比較用の短い動画です。
                    - `Project1-beutl-new-logo-v\(index + 1).mp4`: AI っぽさを直した直後の版です。
                    - `Project1-beutl-new-logo.mp4`: 最初の版です。

                    Finder で開くなら、ターミナルで `open "/Volumes/Transcend/Projects/beutl2-teaser-one-object-per-element/output"` を実行してください。
                    """, id: "m-logo-\(index)")
                .completed()
            return turn.events
        }

        func summary(
            _ id: String, _ title: String, provider: String, model: String, state: RemoteAgentState,
            unread: Bool, pinned: Bool = false, at: Date
        ) -> RemoteThreadSummary {
            RemoteThreadSummary(
                id: id, title: title, provider: provider, isPinned: pinned, isArchived: false, isUnread: unread,
                state: state, updatedAt: iso(at), model: model, lastActivityAt: iso(at))
        }

        return [
            "launch-teaser": [
                Thread(
                    summary: summary(introThread, "Tighten the intro and add title cards", provider: "claude",
                                     model: "claude-opus-5-5", state: .needsApproval, unread: false, pinned: true,
                                     at: ago(1)),
                    events: first.events + second.events, isRunning: true),
                Thread(
                    summary: summary(gradeThread, "Color grade the B-roll", provider: "codex", model: "gpt-6.2",
                                     state: .idle, unread: true, at: ago(50)),
                    events: grade.events),
                Thread(
                    summary: summary(musicThread, "Pick music for the outro", provider: "claude",
                                     model: "claude-sonnet-5-5", state: .idle, unread: false, at: ago(60 * 5)),
                    events: music.events),
                Thread(
                    summary: summary(styleThread, "Choose a title card style", provider: "claude",
                                     model: "claude-opus-5-5", state: .idle, unread: false, at: ago(21)),
                    events: style.events),
                Thread(
                    summary: summary(formThread, "Tune the title card details", provider: "claude",
                                     model: "claude-opus-5-5", state: .idle, unread: false, at: ago(23)),
                    events: form.events),
                Thread(
                    summary: summary(reviewThread, "Review the grade and easing", provider: "codex",
                                     model: "gpt-6.2", state: .idle, unread: false, at: ago(17)),
                    events: review.events),
                Thread(
                    summary: summary(compareThread, "Compare the title card looks", provider: "codex",
                                     model: "gpt-6.2", state: .idle, unread: false, at: ago(19)),
                    events: compare.events),
            ],
            "travel-vlog": [
                Thread(
                    summary: summary(routeThread, "Route map between the temples", provider: "claude",
                                     model: "claude-opus-5-5", state: .needsApproval, unread: true, at: ago(39)),
                    events: route.events, isRunning: true),
            ],
            "title-tests": [
                Thread(
                    summary: summary(logoThread, "Beutl のロゴを変更", provider: "claude", model: "claude-opus-5-5",
                                     state: .idle, unread: false, at: ago(60)),
                    events: logo),
            ],
        ]
    }
}
