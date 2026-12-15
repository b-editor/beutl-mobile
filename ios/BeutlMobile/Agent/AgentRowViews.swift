import SwiftUI

// The thread's feed follows the layout of T3 Code's mobile app (MIT, see THIRD_PARTY_NOTICES.md): a right-aligned user
// bubble, the agent's text without one, each turn's work folded into "Worked for …" with one-line rows 1 pt apart, and
// the reply after it. Colours are Beutl's.

/// Colour roles of the feed, in Beutl's DarkBorder palette.
enum AgentPalette {
    // The user's bubble and the approval / question cards use T3 Code mobile's dark surfaces (user-bubble, card-alt and
    // its border), which are neutral, not brand colours.
    // The user's bubble and the approval / question cards share the code block's surface: the system's quaternary
    // fill, a light translucent layer over the blurred frame, with no border.
    static let surface = AnyShapeStyle(.fill.quaternary)
    static let card = BeutlTheme.surface
    static let border = BeutlTheme.strokeStrong
    static let borderSubtle = BeutlTheme.stroke
    static let muted = BeutlTheme.textSecondary
    static let subtle = BeutlTheme.textTertiary
    static let danger = BeutlTheme.missing
}

/// One row of the conversation with the space the feed leaves under a row of its kind.
struct AgentRowView: View {
    let row: AgentRow
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        switch row {
        case .user(let message):
            UserMessageRow(message: message).padding(.bottom, 8)
        case .reply(let reply):
            ReplyRow(reply: reply).padding(.bottom, reply.isFinal ? 20 : 4)
        case .work(let section):
            WorkSectionRow(section: section, model: model, expanded: $expanded).padding(.bottom, 4)
        case .divider(let divider):
            DividerRow(divider: divider).padding(.bottom, 12)
        case .surface(let card):
            AgentSurfaceCardView(card: card, model: model).padding(.bottom, 12)
        }
    }
}

// MARK: Messages

private struct UserMessageRow: View {
    let message: AgentRow.AgentUserMessage

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(message.attachments, id: \.self) { label in
                    Label(label, systemImage: "doc")
                        .font(.footnote)
                        .foregroundStyle(AgentPalette.muted)
                        .lineLimit(1)
                }
                if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    MarkdownView(message.text)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(AgentPalette.surface, in: .rect(cornerRadius: 20, style: .continuous))
            if let time = message.time {
                MessageTime(time: time)
                    .padding(.trailing, 2)
            }
        }
        // The bubble takes at most 85% of the width.
        .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in width * 0.85 }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ReplyRow: View {
    let reply: AgentRow.AgentReply

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MarkdownView(reply.text)
            if reply.isFinal {
                HStack(spacing: 4) {
                    Button {
                        UIPasteboard.general.string = reply.text
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AgentPalette.muted)
                    .accessibilityLabel("Copy response")
                    if let time = reply.time {
                        MessageTime(time: time)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "16:42", under a message.
private struct MessageTime: View {
    let time: Date

    var body: some View {
        Text(time, format: .dateTime.hour().minute())
            .font(.footnote.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(AgentPalette.muted)
    }
}

// MARK: Work

/// A turn's work: "Working for 12s" while it runs, then "Worked for 42s", folded, over a hairline.
private struct WorkSectionRow: View {
    let section: AgentRow.AgentWorkSection
    let model: AgentThreadModel
    @Binding var expanded: Set<String>

    var body: some View {
        let open = section.isRunning || expanded.contains(section.id)
        VStack(alignment: .leading, spacing: 0) {
            if section.id.hasPrefix("loose/") {
                entries
            } else {
                Button {
                    toggle(section.id, in: $expanded)
                } label: {
                    HStack(spacing: 6) {
                        WorkTime(section: section)
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(AgentPalette.muted)
                        Spacer(minLength: 0)
                        if !section.isRunning {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(AgentPalette.subtle)
                                .rotationEffect(.degrees(open ? 90 : 0))
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 42)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(section.isRunning)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(AgentPalette.borderSubtle).frame(height: 1)
                }
                .padding(.bottom, 4)
                if open {
                    entries
                        .transition(.opacity)
                }
            }
        }
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(section.entries) { entry in
                AgentEntryView(entry: entry, model: model, expanded: $expanded)
            }
        }
    }
}

@MainActor
private func toggle(_ id: String, in expanded: Binding<Set<String>>) {
    UISelectionFeedbackGenerator().selectionChanged()
    withAnimation(.linear(duration: 0.18)) {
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
            ReplyRow(reply: reply).padding(.vertical, 4)
        case .reasoning(let thought):
            ReasoningRow(thought: thought, expanded: $expanded)
        case .tool(let call):
            ToolCallRow(call: call, model: model, expanded: $expanded)
        case .toolGroup(let group):
            ToolGroupRow(group: group, model: model, expanded: $expanded)
        case .plan(let plan):
            PlanCard(plan: plan).padding(.vertical, 8)
        case .resolution(let resolution):
            WorkRow(symbol: resolution.isPositive ? "checkmark.circle" : "xmark.circle") {
                Text(resolution.text)
            }
        case .notice(let notice):
            NoticeRow(notice: notice)
        case .history(let history):
            HistoryRow(history: history, expanded: $expanded)
        }
    }
}

/// A one-line work row: a 24 pt icon slot, the label, and a chevron when it opens.
private struct WorkRow<Label: View, Detail: View>: View {
    let symbol: String
    var id: String?
    var expanded: Binding<Set<String>>?
    var isRunning = false
    var isFailed = false
    @ViewBuilder var label: Label
    @ViewBuilder var detail: Detail

    private var canExpand: Bool { id != nil && expanded != nil && Detail.self != EmptyView.self }
    private var isOpen: Bool { id.map { expanded?.wrappedValue.contains($0) ?? false } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if let id, let expanded, canExpand { toggle(id, in: expanded) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isFailed ? AgentPalette.danger.opacity(0.4) : AgentPalette.subtle)
                        .frame(width: 24, height: 24)
                    label
                        .font(.subheadline)
                        .foregroundStyle(AgentPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .modifier(Shimmer(isActive: isRunning))
                    Spacer(minLength: 0)
                    if isFailed {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AgentPalette.danger)
                            .frame(width: 16, height: 16)
                    }
                    if canExpand {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AgentPalette.subtle)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .frame(width: 16, height: 16)
                    }
                }
                .padding(.horizontal, 2)
                .frame(minHeight: 28)
                .contentShape(.rect)
            }
            .buttonStyle(WorkRowButtonStyle())
            .disabled(!canExpand)
            if isOpen {
                ScrollView {
                    detail
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 30)
                        .padding(.top, 2)
                        .padding(.bottom, 4)
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
            }
        }
    }
}

extension WorkRow where Detail == EmptyView {
    init(symbol: String, isFailed: Bool = false, @ViewBuilder label: () -> Label) {
        self.init(symbol: symbol, isFailed: isFailed, label: label, detail: { EmptyView() })
    }
}

private struct WorkRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 6, style: .continuous))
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
                .foregroundStyle(AgentPalette.muted)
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
        WorkRow(symbol: symbol, id: call.id, expanded: $expanded, isRunning: call.isInProgress, isFailed: call.isFailed) {
            label
        } detail: {
            detail
        }
        .accessibilityHint(call.statusLabel)
    }

    private var label: Text {
        let name = Text(call.isInProgress ? call.heading : call.name).foregroundStyle(BeutlTheme.textPrimary)
        guard let summary = call.activitySummary else { return name }
        return Text("\(name)  \(summary)")
    }

    private var symbol: String {
        if call.isBackgroundWork { return "person.2" }
        if call.isCommand { return "terminal" }
        if call.isInspection { return "magnifyingglass" }
        if call.hasImageOutput { return "photo" }
        if ["Edit", "Write", "File change"].contains(call.name) { return "square.and.pencil" }
        return "wrench"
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
        VStack(alignment: .leading, spacing: 6) {
            if let input, !input.isEmpty {
                Text(input)
                    .font(.caption.monospaced())
                    .lineSpacing(3)
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .textSelection(.enabled)
            }
            if call.isCut, whole == nil, !loadFailed {
                Text("Loading output…").font(.caption).foregroundStyle(AgentPalette.muted)
            } else if !images.isEmpty || output?.isEmpty == false {
                ForEach(Array(images.enumerated()), id: \.offset) { _, part in
                    imageOutput(part)
                }
                if let output, !output.isEmpty {
                    Text(output)
                        .font(.caption.monospaced())
                        .lineSpacing(3)
                        .foregroundStyle(AgentPalette.muted)
                        .textSelection(.enabled)
                }
            } else if !call.isInProgress {
                Text(loadFailed ? "Output is no longer available." : "No output.")
                    .font(.caption)
                    .foregroundStyle(AgentPalette.muted)
            }
            if whole?.isComplete == false {
                Text("Too large to send whole; parts are shortened.")
                    .font(.caption)
                    .foregroundStyle(AgentPalette.subtle)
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
                .frame(maxWidth: 320, maxHeight: 160, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("Tool output image")
        } else {
            Text("Image preview unavailable.")
                .font(.caption)
                .foregroundStyle(AgentPalette.muted)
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
        WorkRow(symbol: "wrench", id: group.id, expanded: $expanded, isFailed: group.hasFailure) {
            Text(group.label)
        } detail: {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(group.entries) { entry in
                    AgentEntryView(entry: entry, model: model, expanded: $expanded)
                }
            }
            .padding(.leading, -30)
        }
        .accessibilityHint("Shows \(group.tools.count) tool calls")
    }
}

/// The agent's plan: a card with its title and progress, the explanation and the steps.
private struct PlanCard: View {
    let plan: AgentPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Plan").font(.body.weight(.bold))
                Spacer()
                Text(plan.progress)
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(AgentPalette.muted)
            }
            if let explanation = plan.explanation, !explanation.isEmpty {
                Text(explanation).font(.subheadline).foregroundStyle(AgentPalette.muted)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: Self.symbol(step.status))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Self.color(step.status))
                        Text(step.text)
                            .font(.subheadline)
                            .foregroundStyle(step.status == .pending ? AgentPalette.muted : BeutlTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(Self.status(step.status))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AgentPalette.surface, in: .rect(cornerRadius: 20, style: .continuous))
    }

    static func symbol(_ status: AgentPlan.Step.Status) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "circle.dashed"
        case .pending: "circle"
        }
    }

    static func color(_ status: AgentPlan.Step.Status) -> Color {
        switch status {
        case .completed: BeutlTheme.online
        case .inProgress: BeutlTheme.accent
        case .pending: AgentPalette.subtle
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

/// A failed turn as an error row (the error under it), a stop or a warning as a plain row.
private struct NoticeRow: View {
    let notice: AgentNotice

    var body: some View {
        if notice.kind == .failed {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 24, height: 24)
                    Text(notice.text).font(.subheadline.weight(.medium))
                }
                .foregroundStyle(AgentPalette.danger)
                if let detail = notice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .textSelection(.enabled)
                        .padding(.leading, 28)
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)
        } else {
            WorkRow(symbol: notice.kind == .info ? "stop.circle" : "exclamationmark.triangle") {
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
                        Text(change).font(.subheadline).foregroundStyle(AgentPalette.muted)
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
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                Text(divider.text).font(.footnote.weight(.medium))
            }
            .foregroundStyle(AgentPalette.muted)
            .layoutPriority(1)
            line
        }
        .padding(4)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle().fill(AgentPalette.border).frame(minWidth: 16, maxHeight: 1)
    }

    private var symbol: String {
        switch divider.kind {
        case .compacted: "arrow.down.right.and.arrow.up.left"
        case .cleared: "arrow.counterclockwise"
        case .model, .provider: "arrow.left.arrow.right"
        }
    }
}

/// What the agent does now, at the end of the feed: a "Thinking" row that shimmers.
struct LiveStatusRow: View {
    let activity: AgentActivity

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 6) {
                Image(systemName: activity.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AgentPalette.subtle)
                    .opacity(0.7)
                    .frame(width: 24, height: 24)
                Text(activity.label(now: context.date))
                    .font(.subheadline)
                    .foregroundStyle(AgentPalette.muted)
                    .lineLimit(1)
                    .modifier(Shimmer(isActive: true))
            }
            .padding(.horizontal, 2)
            .frame(minHeight: 32)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A highlight that sweeps across text while something runs. Off with Reduce Motion.
struct Shimmer: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if isActive, !reduceMotion {
            content.overlay {
                TimelineView(.animation) { context in
                    GeometryReader { geometry in
                        let cycle = 2.4, sweep = 1.2
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
                        let progress = min(phase / sweep, 1)
                        let band: CGFloat = 64
                        let x = -band + (geometry.size.width + band * 2) * progress
                        content
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .mask(alignment: .leading) {
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.6), .white, .white.opacity(0.6), .clear],
                                    startPoint: .leading, endPoint: .trailing)
                                    .frame(width: band)
                                    .offset(x: x)
                            }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        } else {
            content
        }
    }
}
