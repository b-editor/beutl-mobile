import Foundation

/// A thread's conversation as rows, built from its turns the way Beutl's desktop Agent tab builds its timeline
/// (b-editor/beutl `src/Beutl.Editor.Components/AgentTab/AgentThreadTimeline.cs` and
/// `AgentTabViewModel.Timeline.cs`):
///
/// - A user message, then the turn's work in one section ("Working 12s" while it runs, "Worked for 42.3s" after),
///   then the turn's reply. The section is open while the turn runs and folds when it ends.
/// - The reply is the last message the agent wrote outside a subagent, unless a thought, a permission or a question
///   came after it, or the turn failed or stopped; it then stays in the section.
/// - Finished tool calls next to each other (with the thoughts between them) fold into one row ("Ran 3 tools").
/// - A permission or a question waits in a card in the composer's place (``AgentTimeline/pendingPermissions``,
///   ``AgentTimeline/pendingQuestion``); once answered, a row in the section says how.
/// - Compaction, a cleared context and a change of model or provider are dividers between the rows.
struct AgentTimeline: Equatable, Sendable {
    var rows: [AgentRow] = []
    /// What the latest turn does, said at the end of the conversation while it runs, unless its row says it already.
    var liveStatus: AgentActivity?
    /// Permission requests the running turn waits on, oldest first.
    var pendingPermissions: [AgentPermissionRequest] = []
    /// The question the running turn waits on.
    var pendingQuestion: AgentQuestionRequest?
    /// The model and reasoning effort the thread changed to last, if it did.
    var model: String?
    var effort: String?

    /// Builds the rows for `turns`. `isRunning` says whether the latest turn still runs (the subscription's word);
    /// a turn that ended without saying so is finished at its last event, its running tools stopped, as the desktop
    /// does when it restores a thread.
    static func build(_ turns: [AgentTurn], isRunning: Bool,
                      surfaceCache: [String: AgentSurfaceFetchResult] = [:],
                      surfaceErrors: Set<String> = [],
                      localStates: [String: AgentSurfaceLocalState] = [:]) -> AgentTimeline {
        var builder = Builder(surfaceCache: surfaceCache, surfaceErrors: surfaceErrors, localStates: localStates)
        let latest = turns.last?.turnId
        for turn in turns {
            if let turnId = turn.turnId, let first = turn.events.first {
                builder.startCutTurn(turnId, at: first.event)
            }
            for entry in turn.events {
                builder.apply(entry)
            }
            if !(isRunning && turn.turnId == latest), let last = turn.events.last {
                builder.finishUnended(turn.turnId, at: last.event)
            }
        }
        builder.applyLocalStates()
        return builder.timeline(isRunning: isRunning)
    }
}

// MARK: Rows

/// A row of the conversation.
enum AgentRow: Identifiable, Equatable, Sendable {
    case user(AgentUserMessage)
    case reply(AgentReply)
    case work(AgentWorkSection)
    case divider(AgentDivider)
    /// A promoted Generative UI card from a `present_ui` tool call; stays visible when the turn's work folds.
    case surface(AgentSurfaceCard)

    var id: String {
        switch self {
        case .user(let row): row.id
        case .reply(let row): row.id
        case .work(let row): row.id
        case .divider(let row): row.id
        case .surface(let card): card.id
        }
    }

    struct AgentUserMessage: Equatable, Sendable {
        var id: String
        var text: String
        var attachments: [String]
        var time: Date?
    }

    struct AgentReply: Equatable, Sendable {
        var id: String
        var text: String
        var time: Date?
        /// The turn's reply, after its work: it shows its time.
        var isFinal: Bool
    }

    struct AgentWorkSection: Equatable, Sendable {
        var id: String
        var startedAt: Date?
        /// Set once the turn (or this part of it) ended.
        var duration: TimeInterval?
        var entries: [AgentEntry]

        var isRunning: Bool { duration == nil }

        /// Whether its steps show: while the turn runs, and when the user opened it. Rows of no turn always do.
        func isOpen(in expanded: Set<String>) -> Bool {
            isRunning || expanded.contains(id) || id.hasPrefix("loose/")
        }
    }

    struct AgentDivider: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case compacted, cleared, model, provider }

        var id: String
        var kind: Kind
        var text: String
    }
}

/// A row inside a turn's work section.
enum AgentEntry: Identifiable, Equatable, Sendable {
    case message(AgentRow.AgentReply)
    case reasoning(AgentReasoning)
    case tool(AgentToolCall)
    case toolGroup(AgentToolGroup)
    case plan(AgentPlan)
    case resolution(AgentResolution)
    case notice(AgentNotice)
    case history(AgentEditHistory)

    var id: String {
        switch self {
        case .message(let row): row.id
        case .reasoning(let row): row.id
        case .tool(let row): row.id
        case .toolGroup(let row): row.id
        case .plan(let row): row.id
        case .resolution(let row): row.id
        case .notice(let row): row.id
        case .history(let row): row.id
        }
    }
}

struct AgentReasoning: Equatable, Sendable {
    var id: String
    var text: String
    var startedAt: Date?
    /// How long the thought took, once something else came after it.
    var duration: TimeInterval?

    var isFinished: Bool { duration != nil }
}

struct AgentToolCall: Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case pending, running, completed, failed, cancelled
    }

    var id: String
    var toolCallId: String
    /// The name without Beutl's `mcp__beutl__` prefix.
    var name: String
    var serverName: String?
    var status: Status
    var input: String?
    var output: String?
    /// The outputs of the completed call: text, URIs and small images. A cut call fetches the whole from
    /// `threads/toolOutput` when its detail is opened.
    var outputs: [RemoteToolOutputPart] = []
    var hasImageOutput: Bool { outputs.contains { $0.type == "image" } }
    var isBackgroundWork = false
    /// The event was cut to fit a message; `threads/toolOutput` has the rest.
    var isCut = false

    var isInProgress: Bool { status == .pending || status == .running }
    var isFailed: Bool { status == .failed }

    var isCommand: Bool { ["Codex command", "Bash", "PowerShell", "Terminal"].contains(name) }

    var isInspection: Bool {
        ["Read", "Glob", "Grep", "LS", "WebSearch", "WebFetch"].contains(name)
            || (serverName?.lowercased() == "beutl"
                && (name.hasPrefix("get_") || name.hasPrefix("list_") || name.hasPrefix("inspect_")))
    }

    /// Whether it folds into a group with its neighbours: a call of a turn that ended, not background work.
    var canGroup: Bool { !isInProgress && !isBackgroundWork && !hasImageOutput }

    /// The first line of the output, at most 160 characters.
    var activitySummary: String? {
        guard let output else { return nil }
        let trimmed = output.drop { $0.isWhitespace }
        let line = trimmed.prefix { $0 != "\n" && $0 != "\r" }
        return line.isEmpty ? nil : String(line.prefix(160))
    }

    /// What the row says: that the tool runs, while it does, and then its name.
    var heading: String {
        isInProgress ? String(localized: "Running \(name)…") : name
    }

    var statusLabel: String {
        switch status {
        case .pending: String(localized: "Pending")
        case .running: String(localized: "Running")
        case .completed: String(localized: "Completed")
        case .failed: String(localized: "Failed")
        case .cancelled: String(localized: "Stopped")
        }
    }

    /// The SF Symbol for the kind of call, as the desktop picks its icon.
    var symbol: String {
        if isBackgroundWork { return "person.2" }
        if isCommand { return "apple.terminal" }
        if isInspection { return "magnifyingglass" }
        if hasImageOutput { return "photo" }
        if ["Edit", "Write", "File change"].contains(name) { return "pencil" }
        return "wrench.adjustable"
    }

    var canExpand: Bool { input?.isEmpty == false || output?.isEmpty == false || !outputs.isEmpty || isCut }
}

struct AgentToolGroup: Equatable, Sendable {
    var id: String { Self.id(startingWith: entries[0]) }
    var entries: [AgentEntry]

    /// What says in `expanded` whether the group is open. Calls join it at its start when an earlier part of the turn
    /// comes in, so that can be the ID it had when the user opened it.
    func disclosureId(in expanded: Set<String>) -> String {
        entries.lazy.map(Self.id).first(where: expanded.contains) ?? id
    }

    private static func id(startingWith entry: AgentEntry) -> String { "group/\(entry.id)" }

    var tools: [AgentToolCall] {
        entries.compactMap { if case .tool(let call) = $0 { call } else { nil } }
    }

    var hasFailure: Bool { tools.contains(where: \.isFailed) }

    /// "Ran 3 tools", "4 checks", "Ran 2 commands" or "2 commands · 3 tools", with " · 1 thought" when thoughts
    /// fold in too.
    var label: String {
        let tools = tools
        let commands = tools.count(where: \.isCommand)
        let summary: String
        if commands == tools.count {
            summary = String(localized: "Ran \(commands) commands")
        } else if commands > 0 {
            summary = String(localized: "\(commands) commands · \(tools.count - commands) tools")
        } else if tools.allSatisfy(\.isInspection) {
            summary = String(localized: "\(tools.count) checks")
        } else {
            summary = String(localized: "Ran \(tools.count) tools")
        }
        let thoughts = entries.count { if case .reasoning = $0 { true } else { false } }
        switch thoughts {
        case 0: return summary
        case 1: return String(localized: "\(summary) · 1 thought")
        default: return String(localized: "\(summary) · \(thoughts) thoughts")
        }
    }
}

struct AgentPlan: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        enum Status: String, Equatable, Sendable { case pending, inProgress, completed }

        var text: String
        var status: Status
    }

    var id: String
    var steps: [Step]
    var explanation: String?

    /// "1/4".
    var progress: String { "\(steps.count { $0.status == .completed })/\(steps.count)" }
}

/// How a permission or a question was answered.
struct AgentResolution: Equatable, Sendable {
    var id: String
    var isPositive: Bool
    var text: String
}

struct AgentNotice: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case failed, warning, info }

    var id: String
    var kind: Kind
    /// What the row says.
    var text: String
    /// The error behind a failed turn, which the desktop shows in a tooltip.
    var detail: String?
}

/// "Scene edits in this turn: 3", with the edits.
struct AgentEditHistory: Equatable, Sendable {
    var id: String
    var count: Int
    var changes: [String]

    var text: String { String(localized: "Scene edits in this turn: \(count)") }
}

/// A permission the running turn waits on.
struct AgentPermissionRequest: Identifiable, Equatable, Sendable {
    struct Choice: Equatable, Sendable {
        var decision: String
        var label: String
        var detail: String?
    }

    var id: String { requestId }
    var requestId: String
    var toolName: String
    var description: String?
    var choices: [Choice]

    /// "Allow “export_frame” to run?"
    var question: String { String(localized: "Allow “\(toolName)” to run?") }

    /// The choices the desktop offers for the decisions the agent supports: allow once, allow for the session, then
    /// reject once (or always reject when the agent can only do that).
    static func choices(supported: [String]?, serverName: String?) -> [Choice] {
        let supported = supported.map(Set.init)
        var choices: [Choice] = []
        if supported?.contains("allowOnce") ?? true {
            choices.append(Choice(decision: "allowOnce", label: String(localized: "Yes")))
        }
        if supported?.contains("allowAlways") ?? true {
            choices.append(Choice(
                decision: "allowAlways", label: String(localized: "Yes, and don’t ask again for this session"),
                detail: serverName))
        }
        if let supported, supported.contains("rejectAlways"), !supported.contains("rejectOnce") {
            choices.append(Choice(decision: "rejectAlways", label: String(localized: "Always reject")))
        } else {
            choices.append(Choice(decision: "rejectOnce", label: String(localized: "No")))
        }
        return choices
    }
}

/// The questions the running turn waits on.
struct AgentQuestionRequest: Identifiable, Equatable, Sendable {
    struct Question: Equatable, Sendable {
        var id: String
        var header: String?
        var text: String
        var options: [Option]
        var multiSelect: Bool
        var isSecret: Bool
        /// Whether an answer of one's own is allowed besides the options.
        var allowsOther: Bool
    }

    struct Option: Equatable, Sendable {
        var label: String
        var description: String?
    }

    var id: String { requestId }
    var requestId: String
    var questions: [Question]
}

/// What the latest turn is doing, for the live status at the end of the conversation.
enum AgentActivity: Equatable, Sendable {
    case thinking(since: Date?)
    case responding
    case runningTool(String)
    case compacting
    case retrying

    /// The status text, as the desktop's live status says it.
    func label(now: Date) -> String {
        switch self {
        case .thinking(let since):
            if let since, now.timeIntervalSince(since) >= 1 {
                return String(localized: "Thinking… \(AgentDuration.format(now.timeIntervalSince(since), fractional: false))")
            }
            return String(localized: "Thinking…")
        case .responding: return String(localized: "Generating a response…")
        case .runningTool(let name): return String(localized: "Running \(name)…")
        case .compacting: return String(localized: "Compacting context…")
        case .retrying: return String(localized: "Retrying…")
        }
    }

    var symbol: String {
        switch self {
        case .thinking: "brain"
        case .responding: "bubble.left"
        case .runningTool: "wrench.adjustable"
        case .compacting: "arrow.down.right.and.arrow.up.left"
        case .retrying: "arrow.triangle.2.circlepath"
        }
    }
}

/// Reasoning effort names as the desktop shows them.
enum AgentEffort {
    static func label(_ effort: String?) -> String {
        switch effort?.lowercased() {
        case nil: String(localized: "Default")
        case "none": String(localized: "None")
        case "minimal": String(localized: "Minimal")
        case "low": String(localized: "Low")
        case "medium": String(localized: "Medium")
        case "high": String(localized: "High")
        case "xhigh", "extrahigh", "extra-high": String(localized: "Extra High")
        case "max": String(localized: "Max")
        case "ultra": String(localized: "Ultra")
        case let other?: other
        }
    }
}

/// Durations as the desktop writes them: "4.2s", "3m 5s", "1h 2m 3s".
enum AgentDuration {
    static func format(_ seconds: TimeInterval, fractional: Bool) -> String {
        let elapsed = max(0, seconds)
        let whole = Int(elapsed)
        if whole >= 3600 { return String(localized: "\(whole / 3600)h \(whole / 60 % 60)m \(whole % 60)s") }
        if whole >= 60 { return String(localized: "\(whole / 60)m \(whole % 60)s") }
        if fractional {
            let text = elapsed.formatted(.number.precision(.fractionLength(0...1)).locale(.current))
            return String(localized: "\(text)s")
        }
        return String(localized: "\(whole)s")
    }
}

/// Tool names as the desktop shows them: Beutl's own without their `mcp__beutl__` prefix.
enum AgentToolName {
    static let beutlPrefix = "mcp__beutl__"

    static func display(_ name: String) -> String {
        name.hasPrefix(beutlPrefix) ? String(name.dropFirst(beutlPrefix.count)) : name
    }

    /// Whether a tool call belongs to Beutl's own MCP server (a missing server name counts, as on the desktop).
    static func isBeutlServer(_ serverName: String?) -> Bool {
        guard let serverName, !serverName.isEmpty else { return true }
        return serverName.caseInsensitiveCompare("beutl") == .orderedSame
    }
}

/// Names of the agent providers the desktop runs.
enum AgentProvider {
    static func displayName(_ id: String) -> String {
        switch id.lowercased() {
        case "claude", "claude-code", "claudecode": "Claude Code"
        case "codex": "Codex"
        case "gemini", "gemini-cli": "Gemini CLI"
        case "opencode": "OpenCode"
        default: id
        }
    }
}

// MARK: Building

extension AgentTimeline {
    /// Mirrors the desktop's `AgentThreadTimeline`: a flat list of items in the order they came, which
    /// ``timeline(isRunning:)`` then splits into turn sections.
    fileprivate struct Builder {
        enum Item {
            case user(AgentRow.AgentUserMessage, turn: String?)
            case header(turn: String, segment: Int)
            case message(String)
            case reasoning(String)
            case tool(String)
            case plan(String)
            case surface(String)
            case resolution(AgentResolution, turn: String?)
            case notice(AgentNotice, turn: String?)
            case divider(AgentRow.AgentDivider)
            case history(AgentEditHistory, turn: String?)
        }

        struct Header {
            var startedAt: Date?
            var duration: TimeInterval?
            var segment: Int
        }

        struct Message {
            var reply: AgentRow.AgentReply
            var turn: String?
            var receivedCompletion = false
        }

        let surfaceCache: [String: AgentSurfaceFetchResult]
        let surfaceErrors: Set<String>
        let localStates: [String: AgentSurfaceLocalState]
        var items: [Item] = []
        var surfaces: [String: AgentSurfaceCard] = [:]
        var messages: [String: Message] = [:]
        var messageKeys: [String: String] = [:]
        var reasoning: [String: (AgentReasoning, turn: String?)] = [:]
        var openReasoning: [String: String] = [:]
        var tools: [String: (AgentToolCall, turn: String?)] = [:]
        var plans: [String: (AgentPlan, turn: String?)] = [:]
        var headers: [String: Header] = [:]
        /// The earlier parts of a turn, by "turn/segment", when the user wrote again while it ran: how long each took,
        /// and the time of the message that ended it.
        var endedSegments: [String: (duration: TimeInterval, end: String)] = [:]
        var permissionTurns: [String: String?] = [:]
        var replyCandidates: [String: String] = [:]
        var permissions: [String: AgentPermissionRequest] = [:]
        var permissionOrder: [String] = []
        var questions: [String: AgentQuestionRequest] = [:]
        var questionTurns: [String: String?] = [:]
        var phase: (turn: String?, activity: AgentActivity)?
        var model: String?
        var effort: String?
        /// How many rows of a kind began at one time.
        var counters: [String: Int] = [:]
        var currentTime = ""

        init(surfaceCache: [String: AgentSurfaceFetchResult], surfaceErrors: Set<String>,
             localStates: [String: AgentSurfaceLocalState]) {
            self.surfaceCache = surfaceCache
            self.surfaceErrors = surfaceErrors
            self.localStates = localStates
        }

        /// The ID of a row whose event has none: the time of the event that begins it. So the row keeps its ID (and
        /// whether it is open) when earlier events come in, and when the turn is read again: the desktop keeps that
        /// time as it joins the pieces of a thought or a message.
        mutating func nextId(_ kind: String) -> String {
            let id = "\(kind)/\(currentTime)"
            counters[id, default: 0] += 1
            return counters[id] == 1 ? id : "\(id)/\(counters[id]!)"
        }

        // swiftlint:disable:next cyclomatic_complexity function_body_length
        mutating func apply(_ entry: RemoteTimelineEntry) {
            let event = entry.event
            let turn = event.turnId
            currentTime = event.timestamp
            let time = ProjectRow.parseDate(event.timestamp)
            // A thought ends when anything else of its turn comes.
            if case .reasoningDelta = event {} else { finishReasoning(turn, at: time) }

            switch event {
            case .turnStarted:
                startActivity(turn, at: time)

            case .userMessage(let message):
                startActivity(turn, at: time)
                var segment = 0
                if let turn, let previous = headers[turn] {
                    replyCandidates[turn] = nil
                    var duration = previous.duration ?? 0
                    if previous.duration == nil, let start = previous.startedAt, let time {
                        duration = time.timeIntervalSince(start)
                    }
                    endedSegments["\(turn)/\(previous.segment)"] = (duration, message.timestamp)
                    segment = previous.segment + 1
                }
                items.append(.user(AgentRow.AgentUserMessage(
                    id: nextId("user"), text: message.text, attachments: (message.attachments ?? []).map(\.label),
                    time: time), turn: turn))
                if let turn {
                    headers[turn] = Header(startedAt: time, duration: nil, segment: segment)
                    items.append(.header(turn: turn, segment: segment))
                }

            case .assistantTextDelta(let delta):
                guard delta.parentToolCallId == nil else { return }
                let id = message(turn: turn, messageId: delta.messageId, at: time)
                messages[id]?.reply.text += delta.text
                recordReplyCandidate(id, turn: turn)

            case .assistantMessageCompleted(let completed):
                guard completed.parentToolCallId == nil else { return }
                let id = message(turn: turn, messageId: completed.messageId, at: time)
                messages[id]?.reply.text = completed.text
                messages[id]?.receivedCompletion = true
                recordReplyCandidate(id, turn: turn)

            case .reasoningDelta(let delta):
                guard delta.parentToolCallId == nil else { return }
                if let turn { replyCandidates[turn] = nil }
                let key = turn ?? "~"
                if let id = openReasoning[key] {
                    reasoning[id]?.0.text += delta.text
                } else {
                    let id = nextId("reasoning")
                    reasoning[id] = (AgentReasoning(id: id, text: delta.text, startedAt: time), turn)
                    openReasoning[key] = id
                    items.append(.reasoning(id))
                }
                phase = (turn, .thinking(since: time))

            case .toolCallStarted(let started):
                guard started.parentToolCallId == nil else { return }
                let id = tool(started.toolCallId, turn: turn)
                let beutl = started.toolName.hasPrefix(AgentToolName.beutlPrefix)
                tools[id]?.0.name = AgentToolName.display(started.toolName)
                tools[id]?.0.serverName = started.mcpServerName ?? (beutl ? "beutl" : nil)
                tools[id]?.0.input = started.input.flatMap(Self.readable)
                tools[id]?.0.isBackgroundWork = started.isBackground == true || started.subagent != nil
                    || ["Agent", "Task"].contains(started.toolName)
                if entry.isCut == true { tools[id]?.0.isCut = true }

            case .toolCallUpdated(let updated):
                guard updated.parentToolCallId == nil else { return }
                let id = tool(updated.toolCallId, turn: turn)
                if entry.isCut == true { tools[id]?.0.isCut = true }
                tools[id]?.0.status = AgentToolCall.Status(rawValue: updated.status) ?? .running
                if let message = updated.message, !message.isEmpty { tools[id]?.0.output = message }

            case .toolCallCompleted(let completed):
                guard completed.parentToolCallId == nil else { return }
                let id = tool(completed.toolCallId, turn: turn)
                tools[id]?.0.status = AgentToolCall.Status(rawValue: completed.status) ?? .completed
                if entry.isCut == true { tools[id]?.0.isCut = true }
                let outputs = completed.outputs ?? []
                tools[id]?.0.outputs = outputs
                var texts: [String] = []
                for output in outputs where output.type != "image" {
                    if let value = output.text ?? output.uri, !value.isEmpty { texts.append(value) }
                }
                if !texts.isEmpty { tools[id]?.0.output = texts.joined(separator: "\n") }
                if tools[id]?.0.status == .completed {
                    recordPresentUi(turn: turn, toolId: id, toolCallId: completed.toolCallId, outputs: outputs,
                                    isCut: entry.isCut == true)
                }

            case .uiSurfaceStateChanged(let state):
                applySurfaceState(state)

            case .turnPhaseChanged(let change):
                switch change.phase {
                case "responding": phase = (turn, .responding)
                case "runningTool": phase = (turn, .runningTool(AgentToolName.display(change.toolName ?? "")))
                case "compacting": phase = (turn, .compacting)
                case "retrying": phase = (turn, .retrying)
                default: phase = (turn, .thinking(since: time))
                }

            case .permissionRequested(let requested):
                if let turn { replyCandidates[turn] = nil }
                let request = requested.request
                permissions[request.requestId] = AgentPermissionRequest(
                    requestId: request.requestId, toolName: AgentToolName.display(request.toolName),
                    description: request.description,
                    choices: AgentPermissionRequest.choices(
                        supported: request.options?.map(\.decision), serverName: request.mcpServerName))
                permissionOrder.append(request.requestId)
                permissionTurns[request.requestId] = turn

            case .permissionResolved(let resolved):
                guard let request = permissions.removeValue(forKey: resolved.requestId) else { return }
                permissionOrder.removeAll { $0 == resolved.requestId }
                guard resolved.wasPresented != false else { return }
                let label = switch resolved.decision {
                case "allowOnce": String(localized: "Allow once")
                case "allowAlways": String(localized: "Allow for session")
                case "rejectOnce": String(localized: "Reject once")
                default: String(localized: "Always reject")
                }
                items.append(.resolution(AgentResolution(
                    id: nextId("permission"), isPositive: resolved.decision.hasPrefix("allow"),
                    text: "\(label) · \(request.toolName)"), turn: turn))

            case .userQuestionRequested(let requested):
                if let turn { replyCandidates[turn] = nil }
                let request = requested.request
                questions[request.requestId] = AgentQuestionRequest(
                    requestId: request.requestId,
                    questions: request.questions.map {
                        AgentQuestionRequest.Question(
                            id: $0.id, header: $0.header, text: $0.text,
                            options: ($0.options ?? []).map { AgentQuestionRequest.Option(label: $0.label, description: $0.description) },
                            multiSelect: $0.multiSelect ?? false, isSecret: $0.isSecret ?? false,
                            allowsOther: $0.isOther ?? true)
                    })
                questionTurns[request.requestId] = turn

            case .userQuestionResolved(let resolved):
                questions[resolved.requestId] = nil
                items.append(.resolution(AgentResolution(
                    id: nextId("question"), isPositive: resolved.answered,
                    text: resolved.answered ? String(localized: "Answered") : String(localized: "Request closed")),
                    turn: turn))

            case .planUpdated(let update):
                let plan = AgentPlan(
                    id: turn.map { "plan/\($0)" } ?? nextId("plan"),
                    steps: update.steps.map {
                        AgentPlan.Step(text: $0.text, status: AgentPlan.Step.Status(rawValue: $0.status) ?? .pending)
                    },
                    explanation: update.explanation)
                if plans[plan.id] == nil { items.append(.plan(plan.id)) }
                plans[plan.id] = (plan, turn)

            case .contextCompacted:
                items.append(.divider(.init(id: nextId("compacted"), kind: .compacted,
                                            text: String(localized: "Context compacted"))))

            case .compactionCompleted(let completed):
                if completed.succeeded == true {
                    items.append(.divider(.init(id: nextId("compacted"), kind: .compacted,
                                                text: String(localized: "Context compacted"))))
                }

            case .contextCleared:
                items.append(.divider(.init(id: nextId("cleared"), kind: .cleared,
                                            text: String(localized: "Context cleared"))))

            case .threadModelChanged(let change):
                model = change.model
                effort = change.effort
                let text: String
                if change.previousModel != change.model {
                    let from = change.previousModel ?? String(localized: "Default")
                    let to = change.model ?? String(localized: "Default")
                    text = String(localized: "Model · \(from) → \(to)")
                } else {
                    let from = AgentEffort.label(change.previousEffort), to = AgentEffort.label(change.effort)
                    text = String(localized: "Effort · \(from) → \(to)")
                }
                items.append(.divider(.init(id: nextId("model"), kind: .model, text: text)))

            case .threadProviderChanged(let change):
                let from = AgentProvider.displayName(change.previousProviderId)
                let to = AgentProvider.displayName(change.providerId)
                items.append(.divider(.init(id: nextId("provider"), kind: .provider,
                                            text: String(localized: "Provider changed · \(from) → \(to)"))))

            case .turnHistoryRecorded(let history):
                if history.transactionCount.value > 0 {
                    items.append(.history(AgentEditHistory(
                        id: nextId("history"), count: Int(history.transactionCount.value),
                        changes: history.changes ?? []), turn: turn))
                }

            case .errorNotice(let notice):
                addNotice(AgentNotice(id: nextId("notice"), kind: .warning, text: notice.message), turn: turn)

            case .turnCompleted(let completed):
                finishActivity(turn, at: time, durationMs: completed.durationMs?.value)
                if let turn, let id = replyCandidates.removeValue(forKey: turn),
                   messages[id]?.reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                {
                    messages[id]?.reply.isFinal = true
                    // The reply goes after the turn's work.
                    if let index = items.lastIndex(where: { if case .message(id) = $0 { true } else { false } }) {
                        items.append(items.remove(at: index))
                    }
                }

            case .turnFailed(let failed):
                if let turn { replyCandidates[turn] = nil }
                finishActivity(turn, at: time, durationMs: nil)
                finishTools(turn, as: .failed)
                addNotice(AgentNotice(id: nextId("failed"), kind: .failed,
                                      text: String(localized: "The agent turn failed."), detail: failed.error), turn: turn)

            case .turnCancelled:
                if let turn { replyCandidates[turn] = nil }
                finishActivity(turn, at: time, durationMs: nil)
                finishTools(turn, as: .cancelled)
                addNotice(AgentNotice(id: nextId("stopped"), kind: .info, text: String(localized: "Turn stopped.")),
                          turn: turn)

            default:
                break
            }
        }

        /// Promotes a successful Beutl `present_ui` call to a card row, as the desktop's timeline does. A newer or
        /// invalid surface keeps its place as the unavailable card; a cut output fetches the whole call.
        private mutating func recordPresentUi(turn: String?, toolId: String, toolCallId: String,
                                              outputs: [RemoteToolOutputPart], isCut: Bool) {
            guard let tool = tools[toolId]?.0, tool.name == "present_ui",
                  AgentToolName.isBeutlServer(tool.serverName)
            else { return }

            let key = AgentSurfaceCard.key(turnId: turn, toolCallId: toolCallId)
            let (decoded, hasPayload) = AgentUiSurface.decodeToolOutput(parts: outputs)

            if let decoded {
                promoteSurface(decoded, turn: turn, toolCallId: toolCallId)
            } else if hasPayload {
                promoteSurface(.unavailable, turn: turn, toolCallId: toolCallId)
            } else if isCut {
                if let cached = surfaceCache[key] {
                    switch cached {
                    case .surface(let surface): promoteSurface(surface, turn: turn, toolCallId: toolCallId)
                    case .unavailable: promoteSurface(.unavailable, turn: turn, toolCallId: toolCallId)
                    case .noPayload: break
                    }
                } else if surfaces[key] == nil {
                    let cardId = AgentSurfaceCard.id(turnId: turn, toolCallId: toolCallId)
                    surfaces[key] = AgentSurfaceCard(
                        id: cardId, turnId: turn, toolCallId: toolCallId, surface: nil, surfaceId: nil,
                        needsFetch: true, loadFailed: surfaceErrors.contains(key))
                    items.append(.surface(key))
                }
            }
        }

        private mutating func promoteSurface(_ surface: AgentUiSurface, turn: String?, toolCallId: String) {
            let key = AgentSurfaceCard.key(turnId: turn, toolCallId: toolCallId)
            if var existing = surfaces[key] {
                existing.surface = surface
                existing.surfaceId = surface.surfaceId
                existing.needsFetch = false
                existing.loadFailed = false
                surfaces[key] = existing
            } else {
                let cardId = AgentSurfaceCard.id(turnId: turn, toolCallId: toolCallId)
                surfaces[key] = AgentSurfaceCard(
                    id: cardId, turnId: turn, toolCallId: toolCallId, surface: surface,
                    surfaceId: surface.surfaceId)
                items.append(.surface(key))
            }
        }

        /// Applies `uiSurfaceStateChanged`, which records an option applied on a card or a form submitted or skipped,
        /// to the matching promoted card. A state event for another surface or one this build cannot match is ignored.
        private mutating func applySurfaceState(_ state: AgentUiSurfaceStateChanged) {
            let key = AgentSurfaceCard.key(turnId: state.surfaceTurnId, toolCallId: state.toolCallId)
            guard var card = surfaces[key] else { return }
            if let held = card.surface?.surfaceId ?? card.surfaceId, held != state.surfaceId { return }
            if card.surfaceId == nil { card.surfaceId = state.surfaceId }
            if let optionId = state.selectedOptionId, !optionId.isEmpty {
                card.choose(optionId)
            }
            if state.formSkipped == true || state.formValues != nil {
                let skipped = state.formSkipped == true
                card.completeForm(AgentUiFormResult(
                    isSkipped: skipped, values: skipped ? nil : state.formValues))
            }
            surfaces[key] = card
        }

        /// Shows the choices and form results the phone just sent before their state event comes back.
        mutating func applyLocalStates() {
            for (key, state) in localStates {
                guard var card = surfaces[key] else { continue }
                for optionId in state.chosenOptions {
                    card.choose(optionId)
                }
                if let result = state.formResult {
                    card.completeForm(result)
                }
                surfaces[key] = card
            }
        }

        /// A turn whose start is not held (a page of history that starts inside it) gets its section where its
        /// first held event is, so its work folds as a whole turn's does. The section's ID says what ends it, so it
        /// stays one section, folded or open as it was, once the page holding the start comes in. A page that starts
        /// at `turnStarted` has left out the user message before it, so it is cut too.
        mutating func startCutTurn(_ turn: String, at event: AgentTimelineEvent) {
            if case .userMessage = event { return }
            guard headers[turn] == nil else { return }
            headers[turn] = Header(startedAt: ProjectRow.parseDate(event.timestamp), duration: nil, segment: 0)
            items.append(.header(turn: turn, segment: 0))
        }

        /// A turn that ended without saying so (the desktop or the agent stopped): its section and running tools end
        /// at its last event.
        mutating func finishUnended(_ turn: String?, at event: AgentTimelineEvent) {
            guard let turn else { return }
            let time = ProjectRow.parseDate(event.timestamp)
            if headers[turn]?.duration == nil, headers[turn] != nil {
                finishActivity(turn, at: time, durationMs: nil)
                replyCandidates[turn] = nil
            }
            // Also in a turn whose page left out its start: nothing of an ended turn still runs.
            finishTools(turn, as: .cancelled)
            finishReasoning(turn, at: time)
            // A request of a turn that ended is no longer waited on; the desktop drops it too.
            for (id, requestTurn) in permissionTurns where requestTurn == turn { permissions[id] = nil }
            permissionOrder.removeAll { permissions[$0] == nil }
            for (id, questionTurn) in questionTurns where questionTurn == turn { questions[id] = nil }
        }

        private mutating func startActivity(_ turn: String?, at time: Date?) {
            guard let turn, phase?.turn != turn else { return }
            phase = (turn, .thinking(since: time))
        }

        private mutating func finishActivity(_ turn: String?, at time: Date?, durationMs: Int64?) {
            if let turn, var header = headers[turn], header.duration == nil {
                if header.segment == 0, let durationMs {
                    header.duration = Double(durationMs) / 1000
                } else if let start = header.startedAt, let time {
                    header.duration = time.timeIntervalSince(start)
                } else {
                    header.duration = 0
                }
                headers[turn] = header
            }
            if phase?.turn == turn { phase = nil }
        }

        private mutating func finishReasoning(_ turn: String?, at time: Date?) {
            let key = turn ?? "~"
            guard let id = openReasoning.removeValue(forKey: key) else { return }
            if let start = reasoning[id]?.0.startedAt, let time {
                reasoning[id]?.0.duration = max(0, time.timeIntervalSince(start))
            } else {
                reasoning[id]?.0.duration = 0
            }
        }

        private mutating func finishTools(_ turn: String?, as status: AgentToolCall.Status) {
            for (id, value) in tools where value.turn == turn && value.0.isInProgress {
                tools[id]?.0.status = status
            }
        }

        private mutating func addNotice(_ notice: AgentNotice, turn: String?) {
            if case .notice(let previous, let previousTurn)? = items.last, previousTurn == turn,
               previous.text == notice.text, previous.detail == notice.detail { return }
            items.append(.notice(notice, turn: turn))
        }

        /// The message deltas and completions of `messageId` go to; without an ID, the open one until it completes.
        private mutating func message(turn: String?, messageId: String?, at time: Date?) -> String {
            let key = "\(turn ?? "~")/\(messageId ?? "~")"
            if let id = messageKeys[key], let held = messages[id], !(messageId == nil && held.receivedCompletion) {
                return id
            }
            let id = messageId.map { "message/\(turn ?? "~")/\($0)" } ?? nextId("message")
            messages[id] = Message(reply: AgentRow.AgentReply(id: id, text: "", time: time, isFinal: false), turn: turn)
            messageKeys[key] = id
            items.append(.message(id))
            return id
        }

        private mutating func recordReplyCandidate(_ id: String, turn: String?) {
            guard let turn, messages[id]?.reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            else { return }
            replyCandidates[turn] = id
        }

        private mutating func tool(_ toolCallId: String, turn: String?) -> String {
            let id = "tool/\(turn ?? "~")/\(toolCallId)"
            if tools[id] == nil {
                tools[id] = (AgentToolCall(
                    id: id, toolCallId: toolCallId, name: String(localized: "Tool"), serverName: nil, status: .running),
                    turn)
                items.append(.tool(id))
            }
            return id
        }

        /// A tool's input as text: a string as it is, anything else as indented JSON with its characters unescaped.
        static func readable(_ value: JSONValue) -> String? {
            switch value {
            case .null: return nil
            case .string(let text): return text
            default:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
            }
        }

        // MARK: Display

        /// Splits the items into sections as the desktop's `SyncDisplayTimeline` does: after a turn's header, its
        /// items go into its section, except its final reply and dividers; a user message of the turn ends it.
        func timeline(isRunning: Bool) -> AgentTimeline {
            var rows: [AgentRow] = []
            var sections: [Int: [AgentEntry]] = [:]
            var latest: [String: Int] = [:]

            func entry(_ item: Item) -> (AgentEntry, turn: String?)? {
                switch item {
                case .message(let id):
                    guard let message = messages[id], !message.reply.text.isEmpty else { return nil }
                    return (.message(message.reply), message.turn)
                case .reasoning(let id):
                    guard let (row, turn) = reasoning[id] else { return nil }
                    return (.reasoning(row), turn)
                case .tool(let id):
                    guard let (row, turn) = tools[id] else { return nil }
                    return (.tool(row), turn)
                case .plan(let id):
                    guard let (plan, turn) = plans[id] else { return nil }
                    return (.plan(plan), turn)
                case .resolution(let row, let turn): return (.resolution(row), turn)
                case .notice(let row, let turn): return (.notice(row), turn)
                case .history(let row, let turn): return (.history(row), turn)
                default: return nil
                }
            }

            for item in items {
                switch item {
                case .header(let turn, let segment):
                    let header = headers[turn], ended = endedSegments["\(turn)/\(segment)"]
                    rows.append(.work(AgentRow.AgentWorkSection(
                        id: "work/\(turn)" + (ended.map { "/\($0.end)" } ?? ""), startedAt: header?.startedAt,
                        duration: ended?.duration ?? header?.duration, entries: [])))
                    latest[turn] = rows.count - 1
                case .user(let message, let turn):
                    if let turn { latest[turn] = nil }
                    rows.append(.user(message))
                case .surface(let key):
                    if let card = surfaces[key] {
                        rows.append(.surface(card))
                    }
                case .divider(let divider):
                    rows.append(.divider(divider))
                case .message(let id) where messages[id]?.reply.isFinal == true:
                    if let message = messages[id] { rows.append(.reply(message.reply)) }
                default:
                    guard let (value, turn) = entry(item) else { continue }
                    if let turn, let index = latest[turn] {
                        sections[index, default: []].append(value)
                    } else if case .message(let reply) = value {
                        rows.append(.reply(reply))
                    } else {
                        // Rows of no turn the screen holds (a page that starts inside a turn) stand alone.
                        rows.append(.work(AgentRow.AgentWorkSection(
                            id: "loose/\(value.id)", startedAt: nil, duration: 0, entries: [value])))
                    }
                }
            }

            for (index, entries) in sections {
                guard case .work(var section) = rows[index] else { continue }
                section.entries = Self.grouped(entries)
                rows[index] = .work(section)
            }
            rows.removeAll { if case .work(let section) = $0 { !section.isRunning && section.entries.isEmpty } else { false } }

            var timeline = AgentTimeline(rows: rows)
            timeline.model = model
            timeline.effort = effort
            if isRunning, let phase {
                // The row that says it already: the thought being had, or the tool that runs.
                let shownByRow: Bool
                switch phase.activity {
                case .thinking:
                    shownByRow = openReasoning[phase.turn ?? "~"] != nil
                case .runningTool(let name):
                    shownByRow = tools.values.contains { $0.turn == phase.turn && $0.0.isInProgress && $0.0.name == name }
                default:
                    shownByRow = false
                }
                timeline.liveStatus = shownByRow ? nil : phase.activity
            } else if isRunning {
                timeline.liveStatus = .thinking(since: nil)
            }
            timeline.pendingPermissions = permissionOrder.compactMap { permissions[$0] }
            timeline.pendingQuestion = questions.values.sorted { $0.requestId < $1.requestId }.first
            return timeline
        }

        /// Folds runs of finished tool calls (with the finished thoughts between them, not at their ends) into groups.
        static func grouped(_ entries: [AgentEntry]) -> [AgentEntry] {
            func groupable(_ entry: AgentEntry) -> Bool {
                switch entry {
                case .tool(let call): call.canGroup
                case .reasoning(let thought): thought.isFinished
                default: false
                }
            }
            var result: [AgentEntry] = []
            var index = 0
            while index < entries.count {
                guard groupable(entries[index]) else {
                    result.append(entries[index])
                    index += 1
                    continue
                }
                var end = index
                while end + 1 < entries.count, groupable(entries[end + 1]) { end += 1 }
                var first = index, last = end
                while first <= end, case .reasoning = entries[first] { first += 1 }
                while last >= first, case .reasoning = entries[last] { last -= 1 }
                // Thoughts before and after the calls stay outside the group.
                result.append(contentsOf: entries[index..<first])
                if first < last {
                    result.append(.toolGroup(AgentToolGroup(entries: Array(entries[first...last]))))
                } else if first == last {
                    result.append(entries[first])
                }
                if first <= end, last < end { result.append(contentsOf: entries[(last + 1)...end]) }
                index = end + 1
            }
            return result
        }
    }
}

extension AgentTimeline {
    /// A tool's input as text, as the timeline shows it.
    static func readable(_ value: JSONValue) -> String? {
        Builder.readable(value)
    }
}
