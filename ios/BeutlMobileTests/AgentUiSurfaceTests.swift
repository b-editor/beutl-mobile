import Foundation
import Testing
@testable import BeutlMobile

/// Generative UI cards: the wire format the desktop's `present_ui` tool writes, the timeline promotion and state
/// events, and answering a card through `threads/respondSurface`.
@MainActor
struct AgentUiSurfaceTests {
    private static let project = "p"
    private static let thread = "th"
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Fixtures

    /// A surface with every node kind, action and form field the schema has.
    static let styleSurface = #"""
    {
      "surfaceId": "style",
      "title": "Title card style",
      "version": 1,
      "subtitle": "Pick a look for the intro.",
      "badge": "Step 1",
      "body": {
        "kind": "stack",
        "orientation": "vertical",
        "spacing": 10,
        "children": [
          {"kind": "text", "text": "Choose the look", "tone": "heading"},
          {"kind": "metrics", "items": [
            {"label": "Sections", "value": "4", "detail": "Intro · Features · Pricing · Outro"}
          ]},
          {"kind": "optionGallery", "options": [
            {"id": "bold", "title": "Bold centered", "image": "renders/bold.png", "detail": "96 pt", "badge": "Recommended"},
            {"id": "prompt", "title": "Prompt choice", "image": "renders/prompt.png", "action": {"type": "sendPrompt", "label": "Apply", "prompt": "Use the prompt choice."}},
            {"id": "link", "title": "Link choice", "image": "renders/link.png", "action": {"type": "navigate", "label": "Open", "uri": "beutl://scene/main"}},
            {"id": "copy", "title": "Copy choice", "image": "renders/copy.png", "action": {"type": "copy", "label": "Copy", "text": "copy text"}}
          ]},
          {"kind": "compare", "mode": "sideBySide", "before": {"image": "renders/before.png", "label": "Before"}, "after": {"image": "renders/after.png", "label": "After"}},
          {"kind": "easing", "preset": "CubicEaseOut", "label": "Fade", "target": {"objectId": "7f1c34a2-5e6f-4a70-8b9c-1d2e3f4a5b6c", "propertyName": "Opacity", "keyFrameIndex": 0, "keyTimeSeconds": 0.5}},
          {"kind": "propertyEditor", "targets": [{"objectId": "8f1c34a2-5e6f-4a70-8b9c-1d2e3f4a5b6c", "propertyName": "Exposure", "label": "Exposure"}]},
          {"kind": "tool", "toolId": "color_scopes", "label": "Scopes"},
          {"kind": "callout", "severity": "warning", "title": "Heads up", "message": "Under 2 s."},
          {"kind": "actionList", "items": [
            {"title": "Render", "detail": "Export at 14 s", "badge": "PNG", "action": {"type": "sendPrompt", "label": "Render", "prompt": "Render it."}}
          ]},
          {"kind": "divider"},
          {"kind": "form", "submitLabel": "Apply", "skipLabel": "Skip", "fields": [
            {"type": "choice", "id": "timing", "label": "Timing", "required": true, "multiple": true, "options": [{"id": "1.2", "label": "1.2 s"}, {"id": "1.6", "label": "1.6 s"}], "default": ["1.6"]},
            {"type": "number", "id": "size", "label": "Size", "min": 40, "max": 120, "step": 2, "unit": "pt", "default": 72},
            {"type": "color", "id": "accent", "label": "Accent", "default": "#FF2563EB"},
            {"type": "palette", "id": "brand", "label": "Brand", "default": ["#FFEAEBED", "#FF2563EB"], "maxColors": 5},
            {"type": "duration", "id": "fade", "label": "Fade", "default": 0.5, "min": 0, "max": 5},
            {"type": "font", "id": "font", "label": "Font", "options": ["Inter Display", "Noto Sans JP"], "default": "Inter Display"},
            {"type": "toggle", "id": "shadow", "label": "Shadow", "default": true},
            {"type": "text", "id": "kicker", "label": "Kicker", "default": "Beutl 2.0", "placeholder": "Kicker", "maxLength": 80}
          ]}
        ]
      },
      "actions": [
        {"type": "navigate", "label": "Open scene", "uri": "beutl://scene/main"},
        {"type": "copy", "label": "Copy timing", "text": "1.6 s"},
        {"type": "sendPrompt", "label": "Use this style", "prompt": "Use it.", "primary": true}
      ]
    }
    """#

    static func envelope(_ surface: String, uiVersion: Int = 1) -> String {
        #"{"isSuccess":true,"value":{"uiVersion":\#(uiVersion),"surface":\#(surface)}}"#
    }

    static let styleOutput = envelope(styleSurface)

    static func summary(id: String = thread, title: String = "T") -> RemoteThreadSummary {
        RemoteThreadSummary(
            id: id, title: title, provider: "claude", isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: start.formatted(.iso8601))
    }

    static func source(_ events: [AgentTimelineEvent], running: Bool = false) -> FakeAgentSource {
        let remoteProject = RemoteProject(
            id: project, name: "P", path: "/p.bep", isMissing: false, threadCount: 1, unreadThreadCount: 0,
            agentState: .idle, isOpen: true)
        return FakeAgentSource(projects: [remoteProject], threads: [project: [
            FakeAgentSource.Thread(summary: summary(), events: events, isRunning: running),
        ]])
    }

    static func styleTurn() -> FakeTurn {
        FakeTurn(threadId: thread, turnId: "t1", at: start)
            .user("Give me title card options.")
            .tool("call-1", "mcp__beutl__present_ui", output: styleOutput)
            .message("Here is a style card.")
            .completed()
    }

    static func styleSource() -> FakeAgentSource {
        source(styleTurn().events)
    }

    static func entries(_ events: [AgentTimelineEvent], cut: Set<Int> = []) -> [RemoteTimelineEntry] {
        events.enumerated().map { RemoteTimelineEntry(event: $1, isCut: cut.contains($0) ? true : nil) }
    }

    static func cards(_ timeline: AgentTimeline) -> [AgentSurfaceCard] {
        timeline.rows.compactMap {
            if case .surface(let card) = $0 { card } else { nil }
        }
    }

    static func card(_ model: AgentThreadModel) -> AgentSurfaceCard? {
        cards(model.timeline).first
    }

    static func options(in card: AgentSurfaceCard) -> [AgentUiOption] {
        guard case .stack(let children, _, _) = card.surface?.body else { return [] }
        for child in children {
            if case .optionGallery(let options) = child { return options }
        }
        return []
    }

    static func form(in card: AgentSurfaceCard) -> AgentUiFormNode? {
        guard case .stack(let children, _, _) = card.surface?.body else { return nil }
        for child in children {
            if case .form(let form) = child { return form }
        }
        return nil
    }

    static func run(_ model: AgentThreadModel, until condition: @escaping @MainActor () -> Bool) async
        -> Task<Void, Never>
    {
        let task = Task { await model.run() }
        await waitUntil(condition)
        return task
    }

    static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    // MARK: Parsing

    @Test func readsEveryNodeKindAndAction() throws {
        let (decoded, hasPayload) = AgentUiSurface.decodeToolOutput(Self.styleOutput)
        #expect(hasPayload)
        let surface = try #require(decoded)
        #expect(surface.surfaceId == "style")
        #expect(surface.title == "Title card style")
        #expect(surface.subtitle == "Pick a look for the intro.")
        #expect(surface.badge == "Step 1")
        #expect(surface.actions.count == 3)
        guard case .stack(let children, .vertical, 10) = surface.body else {
            Issue.record("not a vertical stack")
            return
        }
        #expect(children.count == 11)

        guard case .text(let text, .heading) = children[0] else { Issue.record("text"); return }
        #expect(text == "Choose the look")
        guard case .metrics(let metrics) = children[1] else { Issue.record("metrics"); return }
        #expect(metrics.first?.label == "Sections")
        #expect(metrics.first?.value == "4")
        guard case .optionGallery(let options) = children[2] else { Issue.record("gallery"); return }
        #expect(options.map(\.id) == ["bold", "prompt", "link", "copy"])
        #expect(options[0].detail == "96 pt")
        #expect(options[1].action == .sendPrompt(label: "Apply", prompt: "Use the prompt choice.", primary: false))
        #expect(options[2].action == .navigate(label: "Open", uri: "beutl://scene/main", primary: false))
        #expect(options[3].action == .copy(label: "Copy", text: "copy text", primary: false))
        guard case .compare(let before, let after, .sideBySide) = children[3]
        else { Issue.record("compare"); return }
        #expect(before.label == "Before")
        #expect(after.image == "renders/after.png")
        guard case .easing(let preset, let spline, let target, let label) = children[4]
        else { Issue.record("easing"); return }
        #expect(preset == "CubicEaseOut")
        #expect(spline == nil)
        #expect(target?.keyFrameIndex == 0)
        #expect(label == "Fade")
        guard case .propertyEditor(let targets) = children[5] else { Issue.record("editor"); return }
        #expect(targets.first?.propertyName == "Exposure")
        guard case .tool(let toolId, let toolLabel, _) = children[6] else { Issue.record("tool"); return }
        #expect(toolId == "color_scopes")
        #expect(toolLabel == "Scopes")
        guard case .callout(let message, .warning, let title) = children[7] else { Issue.record("callout"); return }
        #expect(message == "Under 2 s.")
        #expect(title == "Heads up")
        guard case .actionList(let items) = children[8] else { Issue.record("list"); return }
        #expect(items.first?.badge == "PNG")
        guard case .divider = children[9] else { Issue.record("divider"); return }
        guard case .form(let form) = children[10] else { Issue.record("form"); return }
        #expect(form.submitLabel == "Apply")
        #expect(form.fields.map(\.id) == ["timing", "size", "accent", "brand", "fade", "font", "shadow", "kicker"])
        if case .choice(let options, let multiple, let defaults) = form.fields[0].kind {
            #expect(multiple)
            #expect(defaults == ["1.6"])
            #expect(options.count == 2)
        } else {
            Issue.record("choice field")
        }
        if case .number(let min, let max, let step, let unit, let defaultValue) = form.fields[1].kind {
            #expect(min == 40)
            #expect(max == 120)
            #expect(step == 2)
            #expect(unit == "pt")
            #expect(defaultValue == 72)
        } else {
            Issue.record("number field")
        }
        if case .palette(let defaultColors, let maxColors) = form.fields[3].kind {
            #expect(defaultColors == ["#FFEAEBED", "#FF2563EB"])
            #expect(maxColors == 5)
        } else {
            Issue.record("palette field")
        }
        if case .duration(let defaultValue, let min, let max) = form.fields[4].kind {
            #expect(defaultValue == 0.5)
            #expect(min == 0)
            #expect(max == 5)
        } else {
            Issue.record("duration field")
        }
        if case .text(let defaultValue, let placeholder, let maxLength) = form.fields[7].kind {
            #expect(defaultValue == "Beutl 2.0")
            #expect(placeholder == "Kicker")
            #expect(maxLength == 80)
        } else {
            Issue.record("text field")
        }
    }

    @Test func readsADirectSurfaceAndParts() throws {
        let direct = #"{"surfaceId":"direct","title":"Direct","version":1,"body":{"kind":"text","text":"Hi"}}"#
        let (decoded, hasPayload) = AgentUiSurface.decodeToolOutput(direct)
        #expect(hasPayload)
        let surface = try #require(decoded)
        #expect(surface.surfaceId == "direct")
        #expect(surface.body == .text(text: "Hi", tone: .standard))

        let parts = [
            RemoteToolOutputPart(type: "image", mimeType: "image/png", data: "AA=="),
            RemoteToolOutputPart(type: "text", text: Self.styleOutput),
        ]
        #expect(AgentUiSurface.decodeToolOutput(parts: parts).surface?.surfaceId == "style")
    }

    @Test func newerOrInvalidCardsKeepTheirPlaceButGiveNoSurface() {
        let newer = AgentUiSurface.decodeToolOutput(Self.envelope(Self.styleSurface, uiVersion: 2))
        #expect(newer.surface == nil)
        #expect(newer.hasPayload)

        let unknownKind = AgentUiSurface.decodeToolOutput(Self.envelope(
            #"{"surfaceId":"x","title":"X","version":1,"body":{"kind":"hologram"}}"#))
        #expect(unknownKind.surface == nil)
        #expect(unknownKind.hasPayload)

        let failed = AgentUiSurface.decodeToolOutput(
            #"{"isSuccess":false,"value":{"uiVersion":1,"surface":{"surfaceId":"x"}}}"#)
        #expect(failed.surface == nil)
        #expect(!failed.hasPayload)

        let notACard = AgentUiSurface.decodeToolOutput("Moved 3 clips")
        #expect(notACard.surface == nil)
        #expect(!notACard.hasPayload)

        let noVersion = AgentUiSurface.decodeToolOutput(
            #"{"surfaceId":"x","title":"X","body":{"kind":"text","text":"Hi"}}"#)
        #expect(noVersion.surface == nil)
        #expect(!noVersion.hasPayload)

        let directNewer = AgentUiSurface.decodeToolOutput(
            #"{"surfaceId":"x","title":"X","version":2,"body":{"kind":"text","text":"Hi"}}"#)
        #expect(directNewer.surface == nil)
        #expect(directNewer.hasPayload)

        let hugeDuration = AgentUiSurface.decodeToolOutput(Self.envelope(
            #"{"surfaceId":"x","title":"X","version":1,"body":{"kind":"form","fields":[{"type":"duration","id":"d","label":"D","default":1e18}]}}"#))
        #expect(hugeDuration.surface == nil)
        #expect(hugeDuration.hasPayload)

        let tinyStep = AgentUiSurface.decodeToolOutput(Self.envelope(
            #"{"surfaceId":"x","title":"X","version":1,"body":{"kind":"form","fields":[{"type":"number","id":"n","label":"N","min":0,"max":1,"step":1e-320,"default":0.5}]}}"#))
        #expect(tinyStep.surface == nil)
        #expect(tinyStep.hasPayload)
    }

    // MARK: Timeline

    @Test func promotesAPresentUiCardAboveTheFoldedWork() throws {
        let timeline = AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(Self.styleTurn().events))], isRunning: false)
        let card = try #require(Self.cards(timeline).first)
        #expect(card.surface?.title == "Title card style")
        #expect(card.surfaceId == "style")
        #expect(!card.needsFetch)
        #expect(card.toolCallId == "call-1")
        #expect(card.turnId == "t1")
        #expect(timeline.rows.contains {
            if case .surface = $0 { true } else { false }
        })
        // The card is top-level, not one of the folded work rows.
        #expect(timeline.rows.compactMap {
            if case .work(let section) = $0 { section.entries.count } else { nil }
        }.allSatisfy { $0 == 1 })
    }

    @Test func aFailedCallOrAnotherServerGetsNoCard() {
        let failed = FakeTurn(threadId: Self.thread, turnId: "t1", at: Self.start)
            .user("go")
            .toolStarted("call-1", "mcp__beutl__present_ui")
            .toolCompleted("call-1", output: Self.styleOutput, status: "failed")
            .completed()
        #expect(Self.cards(AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(failed.events))], isRunning: false)).isEmpty)

        let otherStart = FakeTurn(threadId: Self.thread, turnId: "t1", at: Self.start)
            .user("go")
            .toolStarted("call-1", "mcp__beutl__present_ui")
        var otherEvents = otherStart.events
        let startedIndex = otherEvents.lastIndex {
            if case .toolCallStarted = $0 { true } else { false }
        }!
        let originalStart = otherEvents[startedIndex]
        if case .toolCallStarted(let started) = originalStart {
            otherEvents[startedIndex] = .toolCallStarted(AgentToolCallStarted(
                toolCallId: started.toolCallId, toolName: started.toolName, mcpServerName: "other",
                input: started.input, threadId: started.threadId, turnId: started.turnId,
                timestamp: started.timestamp))
        }
        otherEvents.append(.toolCallCompleted(AgentToolCallCompleted(
            toolCallId: "call-1", status: "completed",
            outputs: [RemoteToolOutputPart(type: "text", text: Self.styleOutput)],
            threadId: Self.thread, turnId: "t1", timestamp: Self.start.formatted(.iso8601))))
        otherEvents.append(.turnCompleted(AgentTurnCompleted(
            durationMs: 1000, model: nil, threadId: Self.thread, turnId: "t1",
            timestamp: Self.start.formatted(.iso8601))))
        #expect(Self.cards(AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(otherEvents))], isRunning: false)).isEmpty)
    }

    @Test func anUnavailableCardKeepsItsPlace() throws {
        let turn = FakeTurn(threadId: Self.thread, turnId: "t1", at: Self.start)
            .user("go")
            .tool("call-1", "mcp__beutl__present_ui", output: Self.envelope(Self.styleSurface, uiVersion: 2))
            .completed()
        let card = try #require(Self.cards(AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(turn.events))], isRunning: false)).first)
        #expect(card.surface == .unavailable)
        #expect(card.surfaceId == AgentUiSurface.unavailable.surfaceId)
    }

    @Test func aCutPresentUiOutputLoadsItsCardFromTheToolOutput() throws {
        let started = AgentToolCallStarted(
            toolCallId: "call-cut", toolName: "mcp__beutl__present_ui", mcpServerName: "beutl",
            threadId: Self.thread, turnId: "t1", timestamp: Self.start.formatted(.iso8601))
        let completed = AgentToolCallCompleted(
            toolCallId: "call-cut", status: "completed", outputs: nil,
            threadId: Self.thread, turnId: "t1", timestamp: Self.start.formatted(.iso8601))
        let events: [AgentTimelineEvent] = [
            .userMessage(AgentUserMessage(
                text: "go", threadId: Self.thread, turnId: "t1", timestamp: Self.start.formatted(.iso8601))),
            .turnStarted(AgentTurnStarted(
                threadId: Self.thread, turnId: "t1", timestamp: Self.start.formatted(.iso8601))),
            .toolCallStarted(started),
            .toolCallCompleted(completed),
        ]
        let entries = events.enumerated().map {
            RemoteTimelineEntry(event: $1, isCut: $0 == 3 ? true : nil)
        }
        let turn = AgentTurn(turnId: "t1", events: entries)
        let key = AgentSurfaceCard.key(turnId: "t1", toolCallId: "call-cut")

        let loading = try #require(Self.cards(AgentTimeline.build([turn], isRunning: false)).first)
        #expect(loading.needsFetch)
        #expect(loading.surface == nil)

        let (surface, _) = AgentUiSurface.decodeToolOutput(Self.styleOutput)
        let loadedSurface = try #require(surface)
        let loaded = try #require(Self.cards(AgentTimeline.build(
            [turn], isRunning: false, surfaceCache: [key: .surface(loadedSurface)])).first)
        #expect(loaded.surface?.title == "Title card style")
        #expect(!loaded.needsFetch)

        #expect(Self.cards(AgentTimeline.build(
            [turn], isRunning: false, surfaceCache: [key: .noPayload])).isEmpty)

        let failed = AgentTimeline.build([turn], isRunning: false, surfaceErrors: [key])
        let failedCard = try #require(Self.cards(failed).first)
        #expect(failedCard.needsFetch)
        #expect(failedCard.loadFailed)
    }

    @Test func appliesChoiceAndFormStateEvents() throws {
        var events = FakeTurn(threadId: Self.thread, turnId: "t1", at: Self.start)
            .user("go")
            .tool("call-1", "mcp__beutl__present_ui", output: Self.styleOutput)
            .events
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "style", selectedOptionId: "link",
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "style", selectedOptionId: "bold",
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "style", selectedOptionId: "link",
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))
        let values: JSONValue = .object(["timing": .array([.string("1.6")])])
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "style", formValues: values,
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "style", formSkipped: true,
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))
        // A state event for another surface is ignored.
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "other", selectedOptionId: "copy",
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))

        let card = try #require(Self.cards(AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(events))], isRunning: false)).first)
        #expect(card.chosenOptions == ["bold", "link"])
        #expect(card.formResult?.isSkipped == false)
        #expect(card.formResult?.values == values)
    }

    @Test func localChoicesShowUntilTheStateEventComesBack() throws {
        let key = AgentSurfaceCard.key(turnId: "t1", toolCallId: "call-1")
        let values: JSONValue = .object(["kicker": .string("Hi")])
        let local = AgentSurfaceLocalState(
            chosenOptions: ["copy"], formResult: AgentUiFormResult(isSkipped: false, values: values))
        let card = try #require(Self.cards(AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(Self.styleTurn().events))], isRunning: false,
            localStates: [key: local])).first)
        #expect(card.chosenOptions == ["copy"])
        #expect(card.formResult?.values == values)
    }

    // MARK: Form answers

    @Test func writesTheSamePromptsAndAnswerFormatsAsTheDesktop() throws {
        #expect(AgentUiFormAnswers.optionPrompt(
            option: AgentUiOption(id: "bold", title: "Bold centered", image: ""),
            surfaceTitle: "Title card style")
            == "Apply option “Bold centered” (id: bold) from “Title card style”.")
        #expect(AgentUiFormAnswers.skipPrompt(title: "Title card style")
            == "I skipped “Title card style” without answering.")

        let timeline = AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(Self.styleTurn().events))], isRunning: false)
        let styleCard = try #require(Self.cards(timeline).first)
        let form = try #require(Self.form(in: styleCard))
        let values: [String: JSONValue] = [
            "timing": .array([.string("1.6")]),
            "size": .number(72),
            "accent": .string("#FF2563EB"),
            "brand": .array([.string("#FFEAEBED"), .string("#FF2563EB")]),
            "fade": .number(0.5),
            "font": .string("Inter Display"),
            "shadow": .bool(true),
            "kicker": .string("Beutl 2.0"),
        ]
        let prompt = AgentUiFormAnswers.submitPrompt(
            title: "Title card style", form: form, values: values, frameRate: PreviewFrameRate("30/1"))
        #expect(prompt.contains("My answers to “Title card style”:"))
        #expect(prompt.contains("- Timing: 1.6 s"))
        #expect(prompt.contains("- Size: 72 pt"))
        #expect(prompt.contains("- Fade: 00:00:00:15"))
        #expect(prompt.contains("- Shadow: On"))
        #expect(prompt.contains("```json"))
        #expect(prompt.contains(#""timing""#))

        let json = JSONValue.object(values)
        #expect(AgentUiFormAnswers.format(field: form.fields[0], values: json, frameRate: PreviewFrameRate("30/1"))
            == "1.6 s")
        #expect(AgentUiFormAnswers.format(field: form.fields[2], values: json, frameRate: PreviewFrameRate("30/1"))
            == "#FF2563EB")
        #expect(AgentUiFormAnswers.format(field: form.fields[4], values: json, frameRate: PreviewFrameRate("30/1"))
            == "00:00:00:15")
        #expect(AgentUiFormAnswers.format(field: form.fields[6], values: json, frameRate: PreviewFrameRate("30/1"))
            == "On")
        #expect(AgentUiFormAnswers.format(
            field: form.fields[7], values: .object(["kicker": .string("")]), frameRate: PreviewFrameRate("30/1"))
            == nil)
    }

    @Test func readsDurationsAndColorsAsTheDesktopDoes() {
        let rate = PreviewFrameRate("30/1")
        #expect(AgentUiFormAnswers.parseDuration("2.5s", frameRate: rate) == 2.5)
        #expect(AgentUiFormAnswers.parseDuration("75f", frameRate: rate) == 2.5)
        #expect(AgentUiFormAnswers.parseDuration("00:00:02.50", frameRate: rate) == 2.5)
        #expect(AgentUiFormAnswers.parseDuration("00:01:02:15", frameRate: rate) == 62.5)
        #expect(AgentUiFormAnswers.parseDuration("-1s", frameRate: rate) == nil)
        #expect(AgentUiFormAnswers.parseDuration("abc", frameRate: rate) == nil)
        #expect(AgentUiFormAnswers.parseDuration("", frameRate: rate) == nil)

        // Fractional frame rates round-trip through the four-component timecode formatter and parser.
        let ntsc = PreviewFrameRate("30000/1001")
        let frame29 = 29 / ntsc.framesPerSecond
        let text29 = PreviewTimecode.format(frame29, rate: ntsc, showsHours: true)
        #expect(text29 == "00:00:00:29")
        #expect(AgentUiFormAnswers.parseDuration(text29, frameRate: ntsc) == frame29)
        let oneSecond = AgentUiFormAnswers.parseDuration("00:00:01:00", frameRate: ntsc)
        #expect(oneSecond == 30 / ntsc.framesPerSecond)
        #expect(PreviewTimecode.format(oneSecond ?? 0, rate: ntsc, showsHours: true) == "00:00:01:00")

        #expect(AgentUiFormAnswers.parseColor("#FF2563EB") == 0xFF25_63EB)
        #expect(AgentUiFormAnswers.parseColor("#2563EB") == 0xFF25_63EB)
        #expect(AgentUiFormAnswers.parseColor("#XYZ") == nil)
        #expect(AgentUiFormAnswers.formatColor(0xFF25_63EB) == "#FF2563EB")
    }

    // MARK: Model actions

    @Test func applyingAnOptionSendsItWithItsDefaultPrompt() async throws {
        let source = Self.styleSource()
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await Self.run(model) { Self.card(model) != nil }
        defer { task.cancel() }
        let card = try #require(Self.card(model))
        let option = AgentUiOption(id: "bold", title: "Bold centered", image: "")

        #expect(await model.applySurfaceOption(card, option: option, surfaceTitle: "Title card style"))
        #expect(Self.card(model)?.chosenOptionId(in: Self.options(in: card)) == "bold")
        #expect(await source.actions.last == .respondSurface(
            threadId: Self.thread,
            answer: AgentSurfaceAnswer(
                toolCallId: "call-1", surfaceId: "style", surfaceTurnId: "t1", optionId: "bold",
                prompt: "Apply option “Bold centered” (id: bold) from “Title card style”.")))

        // A desktop choice made while the phone's reply is in flight survives the late reply.
        let slowSource = Self.styleSource()
        let slowModel = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: slowSource)
        let slowTask = await Self.run(slowModel) { Self.card(slowModel) != nil }
        defer { slowTask.cancel() }
        let slowCard = try #require(Self.card(slowModel))
        await slowSource.holdReplies()
        let sending = Task {
            await slowModel.applySurfaceOption(
                slowCard,
                option: AgentUiOption(
                    id: "copy", title: "Copy choice", image: "",
                    action: .copy(label: "Copy", text: "copy text", primary: false)),
                surfaceTitle: "Title card style")
        }
        await Self.waitUntil {
            slowModel.isResponding(to: slowCard)
                && Self.card(slowModel)?.chosenOptionId(in: Self.options(in: slowCard)) == "copy"
        }
        await slowSource.send([.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "style", selectedOptionId: "link",
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601)))],
            projectId: Self.project, threadId: Self.thread)
        await Self.waitUntil {
            Self.card(slowModel)?.chosenOptionId(in: Self.options(in: slowCard)) == "link"
        }
        await slowSource.releaseReplies()
        #expect(await sending.value)
        #expect(Self.card(slowModel)?.chosenOptionId(in: Self.options(in: slowCard)) == "link")
    }

    @Test func applyingAnOptionRunsItsOwnPromptLinkOrCopy() async throws {
        let source = Self.styleSource()
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await Self.run(model) { Self.card(model) != nil }
        defer { task.cancel() }
        let card = try #require(Self.card(model))

        let promptOption = AgentUiOption(
            id: "prompt", title: "Prompt choice", image: "",
            action: .sendPrompt(label: "Apply", prompt: "Use the prompt choice.", primary: false))
        #expect(await model.applySurfaceOption(card, option: promptOption, surfaceTitle: "Title card style"))
        #expect(await source.actions.last?.answer.prompt == "Use the prompt choice.")
        #expect(await source.actions.last?.answer.optionId == "prompt")

        let linkOption = AgentUiOption(
            id: "link", title: "Link choice", image: "",
            action: .navigate(label: "Open", uri: "beutl://scene/main", primary: false))
        #expect(await model.applySurfaceOption(card, option: linkOption, surfaceTitle: "Title card style"))
        #expect(await source.actions.last?.answer.navigateUri == "beutl://scene/main")
        #expect(await source.actions.last?.answer.optionId == "link")

        let copyOption = AgentUiOption(
            id: "copy", title: "Copy choice", image: "",
            action: .copy(label: "Copy", text: "copy text", primary: false))
        #expect(await model.applySurfaceOption(card, option: copyOption, surfaceTitle: "Title card style"))
        #expect(await source.actions.last?.answer.optionId == "copy")
        #expect(await source.actions.last?.answer.prompt == nil)
        #expect(await source.actions.last?.answer.navigateUri == nil)
    }

    @Test func submittingAndSkippingAFormSendsItsAnswersAndPrompt() async throws {
        let source = Self.styleSource()
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await Self.run(model) { Self.card(model) != nil }
        defer { task.cancel() }
        let card = try #require(Self.card(model))

        let values: [String: JSONValue] = ["kicker": .string("Hi")]
        #expect(await model.submitSurfaceForm(card, values: values, prompt: "My answers to “Title card style”:"))
        #expect(await source.actions.last?.answer.formValues == .object(values))
        #expect(await source.actions.last?.answer.formSkipped == nil)
        #expect(await source.actions.last?.answer.prompt == "My answers to “Title card style”:")
        #expect(Self.card(model)?.formResult?.values == .object(values))

        let skipSource = Self.styleSource()
        let skipModel = AgentThreadModel(
            projectId: Self.project, threadId: Self.thread, source: skipSource)
        let skipTask = await Self.run(skipModel) { Self.card(skipModel) != nil }
        defer { skipTask.cancel() }
        let skipCard = try #require(Self.card(skipModel))
        #expect(await skipModel.skipSurfaceForm(skipCard, prompt: "I skipped “Title card style” without answering."))
        #expect(await skipSource.actions.last?.answer.formSkipped == true)
        #expect(await skipSource.actions.last?.answer.formValues == nil)
        #expect(Self.card(skipModel)?.formResult?.isSkipped == true)
    }

    @Test func runningACardActionSendsOnlyItsPromptOrLink() async throws {
        let source = Self.styleSource()
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await Self.run(model) { Self.card(model) != nil }
        defer { task.cancel() }
        let card = try #require(Self.card(model))

        #expect(await model.runSurfaceAction(card, action: .sendPrompt(
            label: "Use this style", prompt: "Use it.", primary: true)))
        #expect(await source.actions.last?.answer.prompt == "Use it.")
        #expect(await source.actions.last?.answer.optionId == nil)
        #expect(await source.actions.last?.answer.formValues == nil)
        #expect(await source.actions.last?.answer.formSkipped == nil)

        #expect(await model.runSurfaceAction(card, action: .navigate(
            label: "Open scene", uri: "beutl://scene/main", primary: false)))
        #expect(await source.actions.last?.answer.navigateUri == "beutl://scene/main")
        #expect(await source.actions.last?.answer.prompt == nil)
        #expect(await source.actions.last?.answer.optionId == nil)
    }

    @Test func aRefusedCardResponseSaysWhyAndMarksNothing() async throws {
        let source = Self.styleSource()
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await Self.run(model) { Self.card(model) != nil }
        defer { task.cancel() }
        let card = try #require(Self.card(model))

        await source.failNextAction(RemoteRPCError(
            code: AgentActionError.projectNotLoaded, message: "The project is not loaded."))
        let option = AgentUiOption(id: "bold", title: "Bold centered", image: "")
        let applied = await model.applySurfaceOption(card, option: option, surfaceTitle: "Title card style")
        #expect(!applied)
        #expect(model.actionError == "The project isn’t open on the desktop. Go back and open it again.")
        #expect(Self.card(model)?.chosenOptions.isEmpty == true)
        #expect(!model.isResponding(to: card))
    }

    @Test func loadsACutCardAndRetriesAfterAFailure() async throws {
        let source = Self.styleSource()
        await source.setCutToolCalls(["call-1"])
        let model = AgentThreadModel(projectId: Self.project, threadId: Self.thread, source: source)
        let task = await Self.run(model) { Self.card(model)?.needsFetch == true }
        defer { task.cancel() }
        let cutCard = try #require(Self.card(model))
        #expect(cutCard.surface == nil)

        await source.failNextToolOutput(RemoteRPCError(code: RemoteErrorCodes.internalError, message: "Offline."))
        await model.loadSurface(cutCard)
        #expect(Self.card(model)?.loadFailed == true)

        let failedCard = try #require(Self.card(model))
        await model.retrySurface(failedCard)
        await Self.waitUntil { Self.card(model)?.surface != nil }
        #expect(Self.card(model)?.surface?.title == "Title card style")
        #expect(Self.card(model)?.surfaceId == "style")

        // A shortened, incomplete tool output keeps an unavailable row instead of dropping the card.
        let truncatedSource = Self.styleSource()
        await truncatedSource.setCutToolCalls(["call-1"])
        await truncatedSource.truncateToolOutput(true)
        let truncatedModel = AgentThreadModel(
            projectId: Self.project, threadId: Self.thread, source: truncatedSource)
        let truncatedTask = await Self.run(truncatedModel) { Self.card(truncatedModel)?.needsFetch == true }
        defer { truncatedTask.cancel() }
        let truncatedCard = try #require(Self.card(truncatedModel))
        await truncatedModel.loadSurface(truncatedCard)
        await Self.waitUntil { Self.card(truncatedModel)?.surface != nil }
        #expect(Self.card(truncatedModel)?.surface == .unavailable)
        #expect(Self.card(truncatedModel)?.needsFetch == false)
    }

    @Test func aRefusedOptionAnswerCameFromACardOnAnotherSurface() async throws {
        // A state event that names another surface leaves the card's latest choice alone.
        var events = Self.styleTurn().events
        events.append(.uiSurfaceStateChanged(AgentUiSurfaceStateChanged(
            surfaceTurnId: "t1", toolCallId: "call-1", surfaceId: "another-card", selectedOptionId: "copy",
            threadId: Self.thread, timestamp: Self.start.formatted(.iso8601))))
        let card = try #require(Self.cards(AgentTimeline.build(
            [AgentTurn(turnId: "t1", events: Self.entries(events))], isRunning: false)).first)
        #expect(card.chosenOptions.isEmpty)
    }
}

private extension FakeAgentSource.Action {
    var answer: AgentSurfaceAnswer {
        if case .respondSurface(_, let answer) = self { answer } else { .init(toolCallId: "", surfaceId: "") }
    }
}
