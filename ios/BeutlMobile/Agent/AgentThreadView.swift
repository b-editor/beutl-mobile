import SwiftUI

/// Opens a thread of the project shown.
struct AgentThreadRoute: Hashable {
    let threadId: String
}

/// A thread's conversation with the desktop's agent, live, laid out as T3 Code's mobile app lays out a thread (MIT, see
/// THIRD_PARTY_NOTICES.md): the feed, then at the bottom a waiting approval over the composer, or a waiting question in
/// the composer's place.
struct AgentThreadView: View {
    @Bindable var model: AgentThreadModel
    /// The model the thread runs on, from the thread list, for the composer's model control.
    var threadModelName: String?
    /// Disclosure rows the user opened (finished turns, thoughts, tool calls, groups).
    @State private var expanded: Set<String> = []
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
                        description: Text("Threads you start in Beutl's Agent tab on the desktop show here."))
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
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private var bottom: some View {
        let question = model.timeline.pendingQuestion
        VStack(spacing: 12) {
            if let permission = model.timeline.pendingPermissions.first {
                ApprovalCard(model: model, request: permission, waiting: model.timeline.pendingPermissions.count)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = model.liveError {
                StatusCapsule(text: LocalizedStringKey(error), symbol: "exclamationmark.triangle",
                              retry: model.canRetryCatchUp ? { model.retryCatchUp() } : nil)
            }
            if let question {
                QuestionCard(model: model, request: question)
                    .id(question.requestId)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                if model.liveError == nil, !model.canAct {
                    StatusCapsule(text: "Replying from the phone comes in a later update")
                }
                AgentComposer(model: model, modelName: model.timeline.model ?? threadModelName,
                              effort: model.timeline.effort,
                              waitsOnApproval: !model.timeline.pendingPermissions.isEmpty)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(.easeOut(duration: 0.22), value: model.timeline.pendingPermissions.first?.requestId)
        .animation(.easeOut(duration: 0.22), value: question?.requestId)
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
private struct StatusCapsule: View {
    let text: LocalizedStringKey
    var symbol = "desktopcomputer"
    /// Shown as "Try Again" after the text, when what failed can be started again.
    var retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Label(text, systemImage: symbol)
            if let retry {
                Button("Try Again", action: retry)
                    .foregroundStyle(BeutlTheme.textPrimary)
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(AgentPalette.muted)
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .capsule)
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

/// A permission the turn waits on, over the composer: what wants to run and the decisions, one button each.
struct ApprovalCard: View {
    let model: AgentThreadModel
    let request: AgentPermissionRequest
    let waiting: Int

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
            if !model.canAct {
                Text("Answer on the desktop for now. Answering from the phone comes in a later update.")
                    .font(.footnote)
                    .foregroundStyle(BeutlTheme.attention)
            }
            VStack(spacing: 8) {
                ForEach(request.choices, id: \.decision) { choice in
                    Button(Self.label(choice)) {
                        Task { try? await model.resolvePermission(request, decision: choice.decision) }
                    }
                    .buttonStyle(PillButtonStyle(kind: Self.kind(choice.decision)))
                }
            }
            .disabled(!model.canAct)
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
            if !model.canAct {
                Text("Answer on the desktop for now. Answering from the phone comes in a later update.")
                    .font(.footnote)
                    .foregroundStyle(BeutlTheme.attention)
            }
            Button("Submit answers") { submit() }
                .buttonStyle(PillButtonStyle(kind: isComplete ? .primary : .secondary))
                .disabled(!model.canAct || !isComplete)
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
        .disabled(!model.canAct)
    }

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
        Task { try? await model.answer(request, answers: answers) }
    }
}

// MARK: Composer

/// The message field: a glass pill with attach, the text, the model, dictation, and send (stop while a turn runs and
/// nothing is typed). Disabled until the desktop takes messages from the phone (b-editor/beutl#5540).
struct AgentComposer: View {
    @Bindable var model: AgentThreadModel
    var modelName: String?
    var effort: String?
    var waitsOnApproval = false
    @FocusState private var isFocused: Bool

    private var draftIsEmpty: Bool { model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
            TextField(placeholder, text: $model.draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($isFocused)
                .frame(minHeight: 36)
                .padding(.vertical, 4)
            if let modelName {
                Menu {
                    Text(modelName)
                    if let effort { Text(AgentEffort.label(effort)) }
                } label: {
                    Image(systemName: "cpu")
                        .font(.system(size: 16))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Choose a model")
                .accessibilityValue(modelName)
            }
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
        .disabled(!model.canAct)
    }

    private var placeholder: String {
        waitsOnApproval ? String(localized: "Send feedback to decline this request") : String(localized: "Ask anything")
    }

    @ViewBuilder
    private var sendButton: some View {
        let stops = model.isRunning && draftIsEmpty
        Button {
            Task {
                if stops { try? await model.stop() } else { try? await model.send() }
            }
        } label: {
            Image(systemName: stops ? "stop.fill" : "arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(stops || !draftIsEmpty ? 1 : 0.38))
                .frame(width: 30, height: 30)
                .background(stops ? BeutlTheme.missing : (draftIsEmpty ? Color.white.opacity(0.12) : BeutlTheme.accent),
                            in: .circle)
                .opacity(model.canAct ? 1 : 0.45)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(!stops && draftIsEmpty)
        .accessibilityLabel(stops ? "Stop turn" : "Send")
    }
}
