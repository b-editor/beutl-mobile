import SwiftUI

// The thread's feed: the user's message in a bubble at the trailing edge, the agent's text without one, each turn's
// work folded into "Worked for …" over a log of its steps joined by a line, and the reply after it.

/// Colour roles of the feed, kept for the generative cards that name them.
enum AgentPalette {
    static let surface = AnyShapeStyle(BeutlTheme.surfaceRaised)
    static let card = BeutlTheme.surface
    static let border = BeutlTheme.border
    static let borderSubtle = BeutlTheme.border
    static let muted = BeutlTheme.textSecondary
    static let subtle = BeutlTheme.textTertiary
    static let danger = BeutlTheme.danger
}

/// One row of the conversation with the space the feed leaves under a row of its kind.
struct AgentRowView: View {
    let row: AgentRow
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        switch row {
        case .user(let message):
            UserMessageRow(message: message).padding(.bottom, 14)
        case .reply(let reply):
            ReplyRow(reply: reply).padding(.bottom, reply.isFinal ? 26 : 8)
        case .work(let section):
            WorkSectionRow(section: section, model: model, expanded: $expanded).padding(.bottom, 10)
        case .divider(let divider):
            DividerRow(divider: divider).padding(.vertical, 10)
        case .surface(let card):
            AgentSurfaceCardView(card: card, model: model).padding(.bottom, 14)
        }
    }
}

// MARK: Messages

private struct UserMessageRow: View {
    let message: AgentRow.AgentUserMessage

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            VStack(alignment: .leading, spacing: 8) {
                if !message.attachments.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(message.attachments, id: \.self) { label in
                            Label(label, systemImage: Self.symbol(label))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(BeutlTheme.textSecondary)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.25), in: .rect(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    MarkdownView(message.text)
                        .foregroundStyle(BeutlTheme.textPrimary)
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 11)
            .background(
                BeutlTheme.surfaceHigh,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20,
                    style: .continuous))
            if let time = message.time {
                MessageTime(time: time)
                    .padding(.trailing, 4)
            }
        }
        // The bubble takes at most 85% of the width.
        .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in width * 0.85 }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private static func symbol(_ label: String) -> String {
        let lower = label.lowercased()
        if lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".heic") {
            return "photo"
        }
        if lower.hasSuffix(".mov") || lower.hasSuffix(".mp4") || lower.hasSuffix(".m4v") { return "film" }
        if lower.contains("frame") { return "viewfinder" }
        return "paperclip"
    }
}

private struct ReplyRow: View {
    let reply: AgentRow.AgentReply
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownView(reply.text)
                .foregroundStyle(BeutlTheme.textPrimary)
            if reply.isFinal {
                HStack(spacing: 2) {
                    Button {
                        UIPasteboard.general.string = reply.text
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "square.on.square")
                            .font(.system(size: 13, weight: .medium))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 30, height: 30)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .accessibilityLabel(copied ? "Copied" : "Copy response")
                    if let time = reply.time {
                        MessageTime(time: time)
                    }
                }
                .padding(.leading, -6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "16:42", under a message.
private struct MessageTime: View {
    let time: Date

    var body: some View {
        Text(time, format: .dateTime.hour().minute())
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(BeutlTheme.textTertiary)
    }
}

// MARK: Work

/// A turn's work: "Working for 12s" while it runs, then "Worked for 42s · 5 steps", folded over a log of its steps.
private struct WorkSectionRow: View {
    let section: AgentRow.AgentWorkSection
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        let open = section.isOpen(in: expanded)
        VStack(alignment: .leading, spacing: 6) {
            if section.id.hasPrefix("loose/") {
                WorkLog(section: section, model: model, expanded: $expanded)
            } else {
                Button {
                    toggle(section.id, in: $expanded)
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(section.isRunning ? BeutlTheme.working.opacity(0.16) : BeutlTheme.surfaceRaised)
                            if section.isRunning {
                                PulseDot(color: BeutlTheme.working, size: 7)
                            } else {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(BeutlTheme.textSecondary)
                            }
                        }
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                        WorkTime(section: section)
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(section.isRunning ? BeutlTheme.textPrimary : BeutlTheme.textSecondary)
                            .modifier(Shimmer(isActive: section.isRunning))
                        if !section.isRunning, stepCount > 0 {
                            Text(stepCount == 1 ? String(localized: "1 step") : String(localized: "\(stepCount) steps"))
                                .font(.subheadline)
                                .foregroundStyle(BeutlTheme.textTertiary)
                        }
                        Spacer(minLength: 0)
                        if !section.isRunning {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(BeutlTheme.textTertiary)
                                .rotationEffect(.degrees(open ? 90 : 0))
                        }
                    }
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(section.isRunning)
                if open {
                    WorkLog(section: section, model: model, expanded: $expanded)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private var stepCount: Int {
        section.entries.reduce(0) { count, entry in
            switch entry {
            case .tool, .reasoning: count + 1
            case .toolGroup(let group): count + group.entries.count
            default: count
            }
        }
    }
}

/// A turn's steps, one under the other, their icons joined by a line.
private struct WorkLog: View {
    let section: AgentRow.AgentWorkSection
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(section.entries) { entry in
                AgentEntryView(entry: entry, model: model, expanded: $expanded)
                    .stepPlace(entry.id)
            }
        }
        .stepLayout(section.id)
        .background(alignment: .leading) {
            Rectangle()
                .fill(BeutlTheme.stroke)
                .frame(width: 1.5)
                .padding(.leading, 12.25)
                .padding(.vertical, 14)
        }
    }
}

@MainActor
private func toggle(_ id: String, in expanded: Binding<Set<String>>) {
    UISelectionFeedbackGenerator().selectionChanged()
    withAnimation(.snappy(duration: 0.24)) {
        if expanded.wrappedValue.contains(id) { expanded.wrappedValue.remove(id) } else { expanded.wrappedValue.insert(id) }
    }
}

private struct WorkTime: View {
    let section: AgentRow.AgentWorkSection

    var body: some View {
        if let duration = section.duration {
            Text("Worked for \(AgentDuration.format(duration, fractional: false))")
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = section.startedAt.map { context.date.timeIntervalSince($0) } ?? 0
                Text("Working for \(AgentDuration.format(elapsed, fractional: false))")
            }
        }
    }
}

/// A row inside a turn's work.
struct AgentEntryView: View {
    let entry: AgentEntry
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        switch entry {
        case .message(let reply):
            ReplyRow(reply: reply)
                .padding(.vertical, 6)
                .padding(.leading, 36)
        case .reasoning(let thought):
            ReasoningRow(thought: thought, expanded: $expanded)
        case .tool(let call):
            ToolCallRow(call: call, model: model, expanded: $expanded)
        case .toolGroup(let group):
            ToolGroupRow(group: group, model: model, expanded: $expanded)
        case .plan(let plan):
            PlanCard(plan: plan)
                .padding(.vertical, 8)
                .padding(.leading, 36)
        case .resolution(let resolution):
            WorkRow(
                symbol: resolution.isPositive ? "checkmark" : "xmark",
                tint: resolution.isPositive ? BeutlTheme.online : BeutlTheme.danger
            ) {
                Text(resolution.text)
            }
        case .notice(let notice):
            NoticeRow(notice: notice)
        case .history(let history):
            HistoryRow(history: history, expanded: $expanded)
        }
    }
}

/// A one-line step: its icon in a disc on the log's line, the label, and a chevron when it opens.
private struct WorkRow<Label: View, Detail: View>: View {
    let symbol: String
    var tint: Color = BeutlTheme.textSecondary
    var id: String?
    var expanded: Binding<Set<String>>?
    var isRunning = false
    var isFailed = false
    /// Opens its detail in the log itself, without a box, as a group's calls do.
    var opensInline = false
    @ViewBuilder var label: Label
    @ViewBuilder var detail: Detail

    private var canExpand: Bool { id != nil && expanded != nil && Detail.self != EmptyView.self }
    private var isOpen: Bool { id.map { expanded?.wrappedValue.contains($0) ?? false } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if let id, let expanded, canExpand { toggle(id, in: expanded) }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(BeutlTheme.background)
                        Circle().fill(isFailed ? BeutlTheme.danger.opacity(0.16) : BeutlTheme.surfaceRaised)
                        Image(systemName: isFailed ? "exclamationmark" : symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isFailed ? BeutlTheme.danger : isRunning ? BeutlTheme.working : tint)
                    }
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
                    label
                        .font(.subheadline)
                        .foregroundStyle(BeutlTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .modifier(Shimmer(isActive: isRunning))
                    Spacer(minLength: 0)
                    if canExpand {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(BeutlTheme.textTertiary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .frame(width: 16, height: 16)
                    }
                }
                .padding(.vertical, 3)
                .padding(.trailing, 4)
                .frame(minHeight: 34)
                .contentShape(.rect)
            }
            .buttonStyle(WorkRowButtonStyle())
            .disabled(!canExpand)
            if isOpen, opensInline {
                detail
                    .transition(.opacity)
            } else if isOpen {
                ScrollView {
                    detail
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .background(BeutlTheme.surface, in: .rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: BeutlTheme.Radius.medium, style: .continuous)
                        .strokeBorder(BeutlTheme.border)
                }
                .padding(.leading, 36)
                .padding(.top, 2)
                .padding(.bottom, 6)
                .transition(.opacity)
            }
        }
    }
}

extension WorkRow where Detail == EmptyView {
    init(symbol: String, tint: Color = BeutlTheme.textSecondary, isFailed: Bool = false,
         @ViewBuilder label: () -> Label) {
        self.init(symbol: symbol, tint: tint, isFailed: isFailed, label: label, detail: { EmptyView() })
    }
}

private struct WorkRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? BeutlTheme.surfaceRaised : .clear,
                        in: .rect(cornerRadius: 10, style: .continuous))
    }
}

private struct ReasoningRow: View {
    let thought: AgentReasoning
    @Binding var expanded: Set<String>

    var body: some View {
        WorkRow(symbol: "brain", id: thought.id, expanded: $expanded, isRunning: !thought.isFinished) {
            if let duration = thought.duration {
                Text("Thought for \(AgentDuration.format(duration, fractional: true))")
            } else {
                Text("Thinking")
            }
        } detail: {
            Text(thought.text)
                .font(.subheadline)
                .foregroundStyle(BeutlTheme.textSecondary)
                .textSelection(.enabled)
        }
    }
}

private struct ToolCallRow: View {
    let call: AgentToolCall
    let model: AgentThreadModel
    @Binding var expanded: Set<String>
    @State private var whole: RemoteToolOutput?
    /// Whether ``whole`` came after the call finished; one fetched while it ran lacks the outputs still to come.
    @State private var wholeIsFinal = false
    @State private var loadFailed = false

    var body: some View {
        WorkRow(symbol: call.symbol, id: call.id, expanded: $expanded, isRunning: call.isInProgress,
                isFailed: call.isFailed) {
            label
        } detail: {
            detail
        }
        .accessibilityHint(call.statusLabel)
    }

    private var label: Text {
        let name = Text(call.isInProgress ? call.heading : call.name)
            .foregroundStyle(BeutlTheme.textPrimary)
            .fontWeight(.medium)
        guard let summary = call.activitySummary else { return name }
        return Text("\(name)  \(Text(summary).foregroundStyle(BeutlTheme.textTertiary))")
    }

    @ViewBuilder
    private var detail: some View {
        let input = whole?.input.flatMap(AgentTimeline.readable) ?? call.input
        let parts = whole?.outputs ?? call.outputs
        let images = parts.filter { $0.type == "image" }
        let texts = parts.compactMap { part -> String? in
            guard part.type != "image", let value = part.text ?? part.uri, !value.isEmpty else { return nil }
            return value
        }
        let output = texts.isEmpty ? call.output : texts.joined(separator: "\n")
        VStack(alignment: .leading, spacing: 10) {
            if let input, !input.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow(text: String(localized: "Input"), tint: BeutlTheme.textTertiary)
                    Text(input)
                        .font(.caption.monospaced())
                        .lineSpacing(3)
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .textSelection(.enabled)
                }
            }
            if call.isCut, whole == nil, !loadFailed {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Loading output…")
                }
                .font(.caption)
                .foregroundStyle(BeutlTheme.textSecondary)
            } else if !images.isEmpty || output?.isEmpty == false {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow(text: String(localized: "Output"), tint: BeutlTheme.textTertiary)
                    ForEach(Array(images.enumerated()), id: \.offset) { _, part in
                        imageOutput(part)
                    }
                    if let output, !output.isEmpty {
                        Text(output)
                            .font(.caption.monospaced())
                            .lineSpacing(3)
                            .foregroundStyle(BeutlTheme.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            } else if !call.isInProgress {
                Text(loadFailed ? "Output is no longer available." : "No output.")
                    .font(.caption)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            if whole?.isComplete == false {
                Text("Too large to send whole; parts are shortened.")
                    .font(.caption)
                    .foregroundStyle(BeutlTheme.textTertiary)
            }
        }
        // Runs again when a call that is open becomes cut, as when it completes with a long output, and when a
        // call fetched while it ran finishes.
        .task(id: [call.isCut, call.isInProgress]) {
            // A cut event lacks parts of its input or output; the whole call comes on request.
            guard call.isCut, whole == nil || !wholeIsFinal else { return }
            loadFailed = false
            do {
                let isFinished = !call.isInProgress
                whole = try await model.toolOutput(call.toolCallId, isFinished: isFinished)
                wholeIsFinal = isFinished
            } catch is CancellationError {
            } catch {
                loadFailed = !Task.isCancelled
            }
        }
    }

    @ViewBuilder
    private func imageOutput(_ part: RemoteToolOutputPart) -> some View {
        if let image = ToolOutputImage.decode(part) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 320, maxHeight: 180, alignment: .leading)
                .clipShape(.rect(cornerRadius: BeutlTheme.Radius.small, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: BeutlTheme.Radius.small, style: .continuous)
                        .strokeBorder(BeutlTheme.border)
                }
                .accessibilityLabel("Tool output image")
        } else {
            Text("Image preview unavailable.")
                .font(.caption)
                .foregroundStyle(BeutlTheme.textSecondary)
        }
    }
}

/// Decodes a tool output's image part. The desktop leaves the base64 data out of long outputs (`isComplete: false`);
/// an image without usable data is shown as unavailable.
enum ToolOutputImage {
    static func decode(_ part: RemoteToolOutputPart) -> UIImage? {
        guard part.type == "image", let data = part.data, !data.isEmpty,
              let decoded = Data(base64Encoded: data, options: [.ignoreUnknownCharacters])
        else { return nil }
        return UIImage(data: decoded)
    }
}

private struct ToolGroupRow: View {
    let group: AgentToolGroup
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        WorkRow(
            symbol: "square.stack.3d.up", id: group.disclosureId(in: expanded), expanded: $expanded,
            isFailed: group.hasFailure, opensInline: true
        ) {
            Text(group.label)
        } detail: {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(group.entries) { entry in
                    AgentEntryView(entry: entry, model: model, expanded: $expanded)
                        .stepPlace(entry.id)
                }
            }
            .stepLayout(group.id)
        }
        .accessibilityHint("Shows \(group.tools.count) tool calls")
    }
}

/// The agent's plan: its title and progress, the explanation and the steps.
private struct PlanCard: View {
    let plan: AgentPlan

    private var done: Int { plan.steps.count { $0.status == .completed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("Plan", systemImage: "list.bullet.clipboard")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                Spacer()
                Text("\(done) of \(plan.steps.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            ProgressView(value: Double(done), total: Double(max(plan.steps.count, 1)))
                .tint(BeutlTheme.online)
                .scaleEffect(y: 0.8)
            if let explanation = plan.explanation, !explanation.isEmpty {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: Self.symbol(step.status))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Self.color(step.status))
                            .symbolEffect(.rotate, options: .repeating, isActive: step.status == .inProgress)
                        Text(step.text)
                            .font(.subheadline)
                            .foregroundStyle(step.status == .pending ? BeutlTheme.textSecondary : BeutlTheme.textPrimary)
                            .strikethrough(step.status == .completed, color: BeutlTheme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(Self.status(step.status))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .beutlCard(radius: BeutlTheme.Radius.large - 2)
    }

    static func symbol(_ status: AgentPlan.Step.Status) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "circle.dotted"
        case .pending: "circle"
        }
    }

    static func color(_ status: AgentPlan.Step.Status) -> Color {
        switch status {
        case .completed: BeutlTheme.online
        case .inProgress: BeutlTheme.working
        case .pending: BeutlTheme.textTertiary
        }
    }

    static func status(_ status: AgentPlan.Step.Status) -> Text {
        switch status {
        case .completed: Text("Completed")
        case .inProgress: Text("Running")
        case .pending: Text("Pending")
        }
    }
}

/// A failed turn as an error box (the error under it), a stop or a warning as a plain step.
private struct NoticeRow: View {
    let notice: AgentNotice

    var body: some View {
        if notice.kind == .failed {
            VStack(alignment: .leading, spacing: 4) {
                Label(notice.text, systemImage: "exclamationmark.octagon.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BeutlTheme.danger)
                if let detail = notice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .textSelection(.enabled)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .beutlCard(
                radius: BeutlTheme.Radius.medium, fill: BeutlTheme.danger.opacity(0.1),
                stroke: BeutlTheme.danger.opacity(0.3))
            .padding(.leading, 36)
            .padding(.vertical, 4)
        } else {
            WorkRow(
                symbol: notice.kind == .info ? "stop.fill" : "exclamationmark.triangle.fill",
                tint: notice.kind == .info ? BeutlTheme.textSecondary : BeutlTheme.attention
            ) {
                Text(notice.text)
            }
        }
    }
}

private struct HistoryRow: View {
    let history: AgentEditHistory
    @Binding var expanded: Set<String>

    var body: some View {
        if history.changes.isEmpty {
            WorkRow(symbol: "clock.arrow.circlepath") { Text(history.text) }
        } else {
            WorkRow(symbol: "clock.arrow.circlepath", id: history.id, expanded: $expanded) {
                Text(history.text)
            } detail: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(history.changes.enumerated()), id: \.offset) { _, change in
                        Text(change).font(.footnote).foregroundStyle(BeutlTheme.textSecondary)
                    }
                }
            }
        }
    }
}

/// A line across the feed with a label in the middle: compaction, a cleared context, a new model.
private struct DividerRow: View {
    let divider: AgentRow.AgentDivider

    var body: some View {
        HStack(spacing: 12) {
            line
            Label(divider.text, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(BeutlTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(BeutlTheme.surface, in: .capsule)
                .overlay { Capsule().strokeBorder(BeutlTheme.border) }
                .layoutPriority(1)
            line
        }
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle().fill(BeutlTheme.stroke).frame(minWidth: 16, maxHeight: 1)
    }

    private var symbol: String {
        switch divider.kind {
        case .compacted: "arrow.down.right.and.arrow.up.left"
        case .cleared: "arrow.counterclockwise"
        case .model, .provider: "arrow.left.arrow.right"
        }
    }
}

/// What the agent does now, at the end of the feed: a "Thinking" line that shimmers.
struct LiveStatusRow: View {
    let activity: AgentActivity

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(BeutlTheme.working.opacity(0.14))
                    Image(systemName: activity.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BeutlTheme.working)
                        .symbolEffect(.pulse, options: .repeating)
                }
                .frame(width: 26, height: 26)
                Text(activity.label(now: context.date))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .lineLimit(1)
                    .modifier(Shimmer(isActive: true))
            }
            .frame(minHeight: 34)
        }
        .accessibilityElement(children: .combine)
    }
}
