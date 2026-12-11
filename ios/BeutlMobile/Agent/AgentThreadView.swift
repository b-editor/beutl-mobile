import SwiftUI

/// A thread's conversation with the desktop's agent, live, laid out as T3 Code's mobile app lays out a thread (MIT, see
/// THIRD_PARTY_NOTICES.md): the feed, then at the bottom a waiting approval over the composer, or a waiting question in
/// the composer's place.
struct AgentThreadView: View {
    @Bindable var model: AgentThreadModel
    /// The model the thread runs on, from the project's threads, for the composer's model control.
    var threadModelName: String?
    /// Disclosure rows the user opened (finished turns, thoughts, tool calls, groups).
    @State private var expanded: Set<String> = []
    /// Where the transcript is scrolled, so it can be put back on its end.
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var follow = TranscriptFollow()
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var maxWidth: CGFloat { sizeClass == .regular ? 960 : .infinity }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottom
                    .frame(maxWidth: maxWidth)
                    .frame(maxWidth: .infinity)
                    // The feed fades out under the composer.
                    .background(alignment: .bottom) {
                        LinearGradient(
                            stops: [
                                .init(color: BeutlTheme.background.opacity(0), location: 0),
                                .init(color: BeutlTheme.background.opacity(0.85), location: 0.25),
                                .init(color: BeutlTheme.background, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                    }
            }
            .task { await model.run() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading where model.transcript.turns.isEmpty:
            ProgressView()
                .controlSize(.large)
        case .failed(let message) where model.transcript.turns.isEmpty:
            ContentUnavailableView {
                Label("Can't Load the Thread", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await model.retry() }
                }
                .buttonStyle(.glassProminent)
            }
        default:
            feed
        }
    }

    private var feed: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.hasEarlier {
                    LoadEarlierButton(isLoading: model.isLoadingEarlier) {
                        Task { await model.loadEarlier() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 12)
                }
                if model.timeline.rows.isEmpty, model.loadState == .loaded {
                    ContentUnavailableView(
                        "No conversation yet", systemImage: "bubble.left.and.text.bubble.right",
                        description: Text("Ask the agent to edit this project."))
                        .frame(maxWidth: 320)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                }
                ForEach(model.timeline.rows) { row in
                    AgentRowView(row: row, model: model, expanded: $expanded)
                }
                if let status = model.timeline.liveStatus {
                    LiveStatusRow(activity: status)
                }
            }
            .frame(maxWidth: maxWidth)
            .padding(.horizontal, sizeClass == .regular ? 20 : 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollPosition($position)
        // The anchor alone loses the end as lazily laid out rows settle and history comes in above them.
        .onScrollPhaseChange { _, phase in
            // A finger resting on the list (.tracking) is not a scroll: content that settles under it must not end
            // the following.
            follow.userScrolling(phase == .interacting || phase == .decelerating)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            TranscriptFollow.distanceFromEnd(
                contentHeight: geometry.contentSize.height, containerHeight: geometry.containerSize.height,
                offset: geometry.contentOffset.y, topInset: geometry.contentInsets.top,
                bottomInset: geometry.contentInsets.bottom)
        } action: { _, distance in
            if follow.geometryChanged(distanceFromEnd: distance) {
                position.scrollTo(edge: .bottom)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private var bottom: some View {
        let question = model.pendingQuestion
        let permissions = model.pendingPermissions
        VStack(spacing: 12) {
            if let permission = permissions.first {
                ApprovalCard(model: model, request: permission, waiting: permissions.count)
                    .id(permission.requestId)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = model.liveError {
                StatusCapsule(text: error, symbol: "exclamationmark.triangle",
                              retry: model.canRetryCatchUp ? { model.retryCatchUp() } : nil)
            }
            if let error = model.actionError {
                StatusCapsule(text: error, symbol: "exclamationmark.circle", tint: BeutlTheme.missing,
                              dismiss: { model.actionError = nil })
            }
            if let question {
                QuestionCard(model: model, request: question)
                    .id(question.requestId)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                if model.queuedMessages > 0 {
                    StatusCapsule(
                        text: model.queuedMessages == 1
                            ? String(localized: "1 message queued. It starts when this turn ends.")
                            : String(localized: "\(model.queuedMessages) messages queued. They start when this turn ends."),
                        symbol: "text.line.last.and.arrowtriangle.forward")
                }
                AgentComposer(
                    text: $model.draft,
                    placeholder: permissions.isEmpty
                        ? String(localized: "Ask anything") : String(localized: "Send feedback to decline this request"),
                    isRunning: model.isRunning, isSending: model.isSending || model.isStopping,
                    onSend: { Task { await model.send() } }, onStop: { Task { await model.stop() } }
                ) {
                    if let modelName = model.timeline.model ?? threadModelName {
                        ThreadModelMenu(modelName: modelName, effort: model.timeline.effort)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(.easeOut(duration: 0.22), value: permissions.first?.requestId)
        .animation(.easeOut(duration: 0.22), value: question?.requestId)
        .animation(.easeOut(duration: 0.22), value: model.actionError)
    }
}

/// "Load earlier activity", over the oldest row held.
private struct LoadEarlierButton: View {
    let isLoading: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "chevron.up").font(.system(size: 12, weight: .semibold))
                }
                Text(isLoading ? "Loading earlier activity…" : "Load earlier activity")
            }
            .font(.footnote.weight(.medium))
        }
        .buttonStyle(.glass)
        .disabled(isLoading)
        // Reaching the top loads by itself too.
        .onAppear(perform: action)
    }
}

/// A glass capsule above the composer that says something about the thread.
struct StatusCapsule: View {
    let text: String
    var symbol = "desktopcomputer"
    /// The symbol's colour; the text's own when nil.
    var tint: Color?
    /// Shown as "Try Again" after the text, when what failed can be started again.
    var retry: (() -> Void)?
    /// Shown as a close button after the text, for a message the user puts away.
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint ?? AgentPalette.muted)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button("Try Again", action: retry)
                    .foregroundStyle(BeutlTheme.textPrimary)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(AgentPalette.muted)
        .padding(.leading, 16)
        .padding(.trailing, dismiss == nil ? 16 : 8)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Cards

/// The shell both request cards share.
private struct RequestCard<Content: View>: View {
    let eyebrow: LocalizedStringKey
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(eyebrow)
                    .font(.caption.weight(.bold))
                    .tracking(1.1)
                    .textCase(.uppercase)
                    .foregroundStyle(AgentPalette.muted)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(AgentPalette.muted)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AgentPalette.surface, in: .rect(cornerRadius: 20, style: .continuous))
    }
}

/// A full-width pill button, as the cards use.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger }
    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(background, in: .capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }

    private var foreground: Color {
        switch kind {
        case .primary: .white
        case .secondary: BeutlTheme.textPrimary
        case .danger: BeutlTheme.missing
        }
    }

    private var background: Color {
        switch kind {
        case .primary: BeutlTheme.accent
        case .secondary: Color.white.opacity(0.1)
        case .danger: BeutlTheme.missing.opacity(0.15)
        }
    }
}

/// A permission the turn waits on, over the composer: what wants to run and the decisions, one button each, as T3
/// Code's mobile approval prompt lays them out. The buttons hold still while an answer is on its way.
struct ApprovalCard: View {
    let model: AgentThreadModel
    let request: AgentPermissionRequest
    let waiting: Int
    @State private var chosen: String?

    var body: some View {
        RequestCard(eyebrow: "Approval needed", trailing: waiting > 1 ? "1 / \(waiting)" : nil) {
            Text(request.question)
                .font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            if let description = request.description, !description.isEmpty {
                ScrollView {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(AgentPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 160)
                .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) {
                ForEach(request.choices, id: \.decision) { choice in
                    Button {
                        chosen = choice.decision
                        Task {
                            await model.resolvePermission(request, decision: choice.decision)
                            chosen = nil
                        }
                    } label: {
                        ZStack {
                            Text(Self.label(choice)).opacity(chosen == choice.decision ? 0 : 1)
                            if chosen == choice.decision { ProgressView().controlSize(.small) }
                        }
                    }
                    .buttonStyle(PillButtonStyle(kind: Self.kind(choice.decision)))
                }
            }
            .disabled(model.respondingRequestId != nil)
        }
    }

    static func label(_ choice: AgentPermissionRequest.Choice) -> String {
        switch choice.decision {
        case "allowOnce": String(localized: "Allow once")
        case "allowAlways": String(localized: "Allow for session")
        case "rejectAlways": String(localized: "Always decline")
        default: String(localized: "Decline")
        }
    }

    static func kind(_ decision: String) -> PillButtonStyle.Kind {
        switch decision {
        case "allowOnce": .primary
        case "allowAlways": .secondary
        default: .danger
        }
    }
}

/// The questions the turn waits on, in the composer's place: each with its header, its options as cards, and an answer
/// of one's own; then Submit answers.
struct QuestionCard: View {
    let model: AgentThreadModel
    let request: AgentQuestionRequest
    @State private var selected: [String: Set<Int>] = [:]
    @State private var texts: [String: String] = [:]

    var body: some View {
        RequestCard(eyebrow: "User input needed") {
            Text(request.questions.count == 1 ? "Answer the question" : "Fill in the pending answers")
                .font(.title3.weight(.bold))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(request.questions, id: \.id) { question in
                        questionView(question)
                    }
                }
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
            Button { submit() } label: {
                ZStack {
                    Text("Submit answers").opacity(isSubmitting ? 0 : 1)
                    if isSubmitting { ProgressView().controlSize(.small) }
                }
            }
            .buttonStyle(PillButtonStyle(kind: isComplete ? .primary : .secondary))
            .disabled(isSubmitting || !isComplete)
        }
    }

    private func questionView(_ question: AgentQuestionRequest.Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.footnote.weight(.bold))
                    .tracking(1)
                    .textCase(.uppercase)
                    .foregroundStyle(AgentPalette.muted)
            }
            MarkdownView(question.text)
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                let isOn = selected[question.id, default: []].contains(index)
                Button {
                    var set = question.multiSelect ? selected[question.id, default: []] : []
                    if isOn { set.remove(index) } else { set.insert(index) }
                    selected[question.id] = set
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.label).font(.subheadline.weight(.bold))
                        if let description = option.description, !description.isEmpty {
                            Text(description).font(.subheadline).foregroundStyle(AgentPalette.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(isOn ? BeutlTheme.accent.opacity(0.1) : Color.white.opacity(0.04),
                                in: .rect(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(isOn ? BeutlTheme.accent : AgentPalette.border)
                    }
                    .contentShape(.rect(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            if question.allowsOther || question.options.isEmpty {
                Group {
                    if question.isSecret {
                        SecureField("Or type a custom answer", text: binding(question.id))
                    } else {
                        TextField("Or type a custom answer", text: binding(question.id), axis: .vertical)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 54)
                .background(Color.white.opacity(0.04), in: .rect(cornerRadius: 16, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(AgentPalette.border) }
            }
        }
        .disabled(isSubmitting)
    }

    private var isSubmitting: Bool { model.respondingRequestId == request.requestId }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { texts[id, default: ""] }, set: { texts[id] = $0 })
    }

    private var isComplete: Bool {
        request.questions.allSatisfy { !answers(for: $0).isEmpty }
    }

    private func answers(for question: AgentQuestionRequest.Question) -> [String] {
        var values = selected[question.id, default: []].sorted().map { question.options[$0].label }
        if let text = texts[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            values.append(text)
        }
        return values
    }

    private func submit() {
        let answers = Dictionary(uniqueKeysWithValues: request.questions.map { ($0.id, answers(for: $0)) })
        Task { await model.answer(request, answers: answers) }
    }
}

// MARK: Composer

/// The message field: a glass pill with attach, the text, the model, dictation, and send (stop while a turn runs and
/// nothing is typed), as T3 Code's mobile composer.
struct AgentComposer<ModelControl: View>: View {
    @Binding var text: String
    var placeholder: String
    var isRunning = false
    /// A message or a Stop is on its way.
    var isSending = false
    /// Whether a message can be sent at all, such as once a provider is chosen.
    var canSend = true
    var onSend: () -> Void
    var onStop: () -> Void = {}
    @ViewBuilder var modelControl: ModelControl
    @FocusState private var isFocused: Bool

    private var textIsEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Menu {
                Button("Add files", systemImage: "paperclip") {}
                Button("Attach current frame", systemImage: "photo") {}
                Button("Attach scene context", systemImage: "film") {}
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Add")
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...4)
                .focused($isFocused)
                .foregroundStyle(BeutlTheme.textPrimary)
                .frame(minHeight: 36)
                .padding(.vertical, 4)
            modelControl
            Button {
                isFocused = true
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 16))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dictate")
            sendButton
        }
        .foregroundStyle(AgentPalette.muted)
        .padding(.vertical, 2)
        .padding(.horizontal, 2)
        .glassEffect(.regular, in: .rect(cornerRadius: 27, style: .continuous))
    }

    @ViewBuilder
    private var sendButton: some View {
        let stops = isRunning && textIsEmpty
        let isActive = stops || (!textIsEmpty && canSend)
        Button {
            if stops { onStop() } else { onSend() }
        } label: {
            ZStack {
                if isSending {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: stops ? "stop.fill" : "arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(isActive ? 1 : 0.38))
                }
            }
            .frame(width: 30, height: 30)
            .background(stops ? BeutlTheme.missing : (isActive ? BeutlTheme.accent : Color.white.opacity(0.12)),
                        in: .circle)
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(isSending || !isActive)
        .accessibilityLabel(stops ? "Stop turn" : "Send")
    }
}

/// The composer's model control in a thread: the model and effort the thread runs on.
struct ThreadModelMenu: View {
    let modelName: String
    var effort: String?

    var body: some View {
        Menu {
            Text(modelName)
            if let effort { Text(AgentEffort.label(effort)) }
        } label: {
            Image(systemName: "cpu")
                .font(.system(size: 16))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Model")
        .accessibilityValue(modelName)
    }
}
