import SwiftUI
import PhotosUI

/// A thread's conversation with the desktop's agent, live: the feed, then at the bottom a waiting approval over the
/// composer, or a waiting question in the composer's place.
struct AgentThreadView: View {
    @Bindable var model: AgentThreadModel
    /// The model the thread runs on, from the project's threads, for the composer's model control.
    var threadModelName: String?
    /// The provider the thread runs on, from the project's threads, for the model control's mark.
    var threadProviderId: String?
    /// The desktop is offline: this is a saved conversation, shown without the composer or request actions.
    var isReadOnly = false
    /// Freezes the preview's frame to mark an area of it for the message; nil while there is no picture to mark.
    var onMarkFrame: (() -> Void)?
    /// Disclosure rows the user opened (finished turns, thoughts, tool calls, groups). Tests begin with some open.
    @State var expanded: Set<String> = FakeData.expandedRows
    /// Where the transcript is scrolled, so it can be put back on its end.
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var follow = TranscriptFollow()
    @State private var place = TranscriptPlace()
    /// The conversation as the feed shows it. Earlier activity waits until nothing moves the feed.
    @State private var shown = FeedConversation()
    /// The layout of what went in last: the first rows, or earlier activity.
    @State private var layout = Layout(number: 0)
    /// Whether the feed goes to its end once it is laid out: the end was on the screen, and no finger moved the feed
    /// since. A thread opens on its end.
    @State private var staysAtEnd = true
    /// Whether the steps of the first row tell their places, as they do just before earlier ones go in. All the time,
    /// it would slow down the scrolling of a long turn.
    @State private var stepsTellPlaces = false
    /// The ID of what lays the step out that tells the position, if a step does.
    @State private var positionLayout: String?
    @State private var showMediaPicker = false
    @State private var pickerItem: PhotosPickerItem?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var maxWidth: CGFloat { sizeClass == .regular ? 820 : .infinity }

    /// Rows settle over a few updates of SwiftUI, however long the phone takes for each. The feed shows nothing new
    /// meanwhile: were the row that tells the position to grow, the text in it would move.
    private struct Layout: Equatable {
        /// Tells one layout from the next.
        var number: Int
        var updatesLeft = 5

        var isDone: Bool { updatesLeft == 0 }
    }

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
                                .init(color: BeutlTheme.background.opacity(0.9), location: 0.3),
                                .init(color: BeutlTheme.background, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                    }
            }
            .onChange(of: loaded, initial: true) { showLoaded() }
            .task { await model.run() }
            .photosPicker(isPresented: $showMediaPicker, selection: $pickerItem,
                          matching: .any(of: [.images, .videos]))
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                pickerItem = nil
                Task {
                    guard let url = await loadPickedMediaFile(item) else {
                        model.actionError = String(localized: "The selected photo or video could not be read.")
                        return
                    }
                    defer { try? FileManager.default.removeItem(at: url) }
                    await model.attachMedia(fileURL: url)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading where model.transcript.turns.isEmpty:
            ProgressView()
                .controlSize(.large)
        case .failed(let message) where model.transcript.turns.isEmpty:
            EmptyStateView(
                symbol: "exclamationmark.triangle", title: String(localized: "Can't Load the Thread"),
                message: message, tint: BeutlTheme.attention
            ) {
                Button("Try Again") {
                    Task { await model.retry() }
                }
                .buttonStyle(.beutl())
            }
        default:
            feed
        }
    }

    /// The conversation as far as it is loaded.
    private var loaded: FeedConversation {
        FeedConversation(
            rows: model.timeline.rows, liveStatus: model.timeline.liveStatus, hasEarlier: model.hasEarlier,
            start: model.transcript.historyStart)
    }

    /// Whether the user reads further up or moves the feed, rather than follow its end.
    private var isReading: Bool { follow.isUserScrolling || !follow.isFollowing }

    /// Shows what is loaded. Earlier activity goes in once nothing moves the feed, and the text being read stays in its
    /// place: SwiftUI gets the rows and the position of one of them in one update.
    private func showLoaded() {
        let loaded = loaded
        guard layout.isDone || loaded.rows.isEmpty else { return }
        guard shown.isBehind(loaded) else {
            shown = loaded
            stepsTellPlaces = false
            return
        }
        guard place.isResting else {
            shown = shown.withLater(of: loaded)
            return
        }
        let next = shown.next(to: loaded)
        let isInFirstRow = next.rows.first?.id == shown.rows.first?.id
        staysAtEnd = !isReading || place.showsEnd(of: shown.rows.last?.id)
        if staysAtEnd, isInFirstRow {
            // A row that grows does not move the end. Rows above can, and leave the feed blank.
            position.scrollTo(edge: .bottom)
        } else if isInFirstRow, !stepsTellPlaces {
            // They will have with the next update.
            stepsTellPlaces = true
            layout = Layout(number: layout.number + 1, updatesLeft: 1)
            return
        } else if let (line, anchor) = place.lineToKeep(from: shown.rows, to: next.rows, expanded: expanded) {
            position = ScrollPosition(id: line.id, anchor: anchor)
            positionLayout = line.layout
        }
        shown = next
        stepsTellPlaces = false
        layout = Layout(number: layout.number + 1)
    }

    /// Lets go of the feed once what went in is laid out.
    private func finishLayout() {
        if staysAtEnd {
            position.scrollTo(edge: .bottom)
        } else if position.viewID != nil {
            position = .leftByUser
        }
        positionLayout = nil
        showLoaded()
    }

    private var feed: some View {
        let loaded = loaded
        let shown = shown.rows.isEmpty ? loaded : shown
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if shown.hasEarlier {
                    LoadEarlierButton(isLoading: model.isLoadingEarlier || shown.isBehind(loaded)) {
                        Task { await model.loadEarlier() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 16)
                }
                if model.timeline.rows.isEmpty, model.loadState == .loaded {
                    EmptyStateView(
                        symbol: "bubble.left.and.text.bubble.right", title: String(localized: "No conversation yet"),
                        message: String(localized: "Ask the agent to edit this project."))
                        .padding(.top, 40)
                }
                ForEach(shown.rows) { row in
                    AgentRowView(row: row, model: model, expanded: $expanded)
                        .tellsStepPlaces(to: stepsTellPlaces && row.id == shown.rows.first?.id ? place : nil)
                        .onGeometryChange(for: TranscriptPlace.Row.self) { [number = layout.number] in
                            .init(frame: $0.frame(in: .scrollView), layout: number)
                        } action: {
                            place.rows[row.id] = $0
                        }
                        .onDisappear { place.rows[row.id] = nil }
                }
                if let status = shown.liveStatus {
                    LiveStatusRow(activity: status)
                }
            }
            // Not always: scrolled to its end, the feed would go by the rows alone, without the room around them.
            .scrollTargetLayout(isEnabled: position.viewID != nil && positionLayout == nil)
            .positionedByStep(in: positionLayout)
            .frame(maxWidth: maxWidth)
            .padding(.horizontal, sizeClass == .regular ? 24 : 18)
            .padding(.top, 14)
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
            place.isResting = phase == .idle
            if phase == .interacting {
                staysAtEnd = false
                // What comes in from now on waits for the finger, also while the first rows are laid out.
                if self.shown.rows.isEmpty { self.shown = shown }
            }
            showLoaded()
        }
        .task(id: layout) {
            // The next task starts with the next update.
            guard !layout.isDone, (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
            layout.updatesLeft -= 1
            if layout.isDone { finishLayout() }
        }
        .onScrollGeometryChange(for: CGSize.self, of: \.containerSize) { place.size = $1 }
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
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    @ViewBuilder
    private var bottom: some View {
        let question = model.pendingQuestion
        let permissions = model.pendingPermissions
        VStack(spacing: 10) {
            if !isReadOnly, let permission = permissions.first {
                ApprovalCard(model: model, request: permission, waiting: permissions.count)
                    .id(permission.requestId)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = model.liveError {
                StatusCapsule(text: error, symbol: "exclamationmark.triangle.fill", tint: BeutlTheme.attention,
                              retry: model.canRetryCatchUp ? { model.retryCatchUp() } : nil)
            }
            if let error = model.actionError {
                StatusCapsule(text: error, symbol: "exclamationmark.circle.fill", tint: BeutlTheme.danger,
                              dismiss: { model.actionError = nil })
            }
            if isReadOnly {
                StatusCapsule(
                    text: String(localized: "Desktop is offline. Showing a saved copy of this conversation."),
                    symbol: "moon.zzz.fill")
            } else if let question {
                QuestionCard(model: model, request: question)
                    .id(question.requestId)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                if model.queuedMessages > 0 {
                    StatusCapsule(
                        text: model.queuedMessages == 1
                            ? String(localized: "1 message queued. It starts when this turn ends.")
                            : String(localized: "\(model.queuedMessages) messages queued. They start when this turn ends."),
                        symbol: "text.line.last.and.arrowtriangle.forward")
                }
                AttachmentTray(
                    frame: model.frame, material: model.material, isUploading: model.isUploadingMaterial,
                    onRemoveFrame: { model.frame = nil }, onRemoveMaterial: { model.material = nil })
                AgentComposer(
                    text: $model.draft,
                    placeholder: permissions.isEmpty
                        ? String(localized: "Ask the agent…")
                        : String(localized: "Send feedback to decline this request"),
                    isRunning: model.isRunning, isSending: model.isSending || model.isStopping,
                    canSend: !model.isUploadingMaterial,
                    onSend: { Task { await model.send() } }, onStop: { Task { await model.stop() } },
                    onPickMedia: { showMediaPicker = true }, onMarkFrame: onMarkFrame
                ) { form in
                    if let modelName = model.timeline.model ?? threadModelName {
                        ThreadModelMenu(
                            providerId: threadProviderId, modelName: modelName, effort: model.timeline.effort, form: form)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .animation(BeutlTheme.appear, value: permissions.first?.requestId)
        .animation(BeutlTheme.appear, value: question?.requestId)
        .animation(BeutlTheme.appear, value: model.actionError)
        .animation(BeutlTheme.appear, value: model.frame?.jpeg.count)
    }
}

/// The frame and the photo or video a message will carry, over the composer, each removable.
struct AttachmentTray: View {
    let frame: RemoteFrameAttachment?
    let material: RemoteMaterial?
    let isUploading: Bool
    let onRemoveFrame: () -> Void
    let onRemoveMaterial: () -> Void

    var body: some View {
        if frame != nil || material != nil || isUploading {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let frame {
                        FrameAttachmentChip(frame: frame, dismiss: onRemoveFrame)
                    }
                    if let material {
                        MaterialAttachmentChip(material: material, isUploading: isUploading, onRemove: onRemoveMaterial)
                    } else if isUploading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Sending photo or video…")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(BeutlTheme.textSecondary)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 52)
                        .glassEffect(.regular, in: .rect(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollClipDisabled()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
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
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                }
                Text(isLoading ? "Loading earlier activity…" : "Load earlier activity")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(BeutlTheme.textSecondary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        // Reaching the top loads by itself too.
        .onAppear(perform: action)
    }
}

// MARK: Cards

/// A permission the turn waits on, over the composer: what wants to run, then the decisions. The leading one, allowing
/// it once, takes a row of its own; the rest share the next. The buttons hold still while an answer is on its way.
struct ApprovalCard: View {
    let model: AgentThreadModel
    let request: AgentPermissionRequest
    let waiting: Int
    @State private var chosen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Eyebrow(text: String(localized: "Approval needed"), symbol: "hand.raised.fill", tint: BeutlTheme.attention)
                Spacer()
                if waiting > 1 {
                    Text("1 of \(waiting)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(BeutlTheme.textSecondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(request.question)
                    .font(.headline)
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let description = request.description, !description.isEmpty {
                    ScrollView {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(BeutlTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 96)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            choices
                .disabled(model.respondingRequestId != nil)
        }
        .padding(16)
        .beutlCard(
            radius: BeutlTheme.Radius.large,
            fill: LinearGradient(
                colors: [BeutlTheme.attention.opacity(0.12), BeutlTheme.surface],
                startPoint: .topLeading, endPoint: .bottom),
            stroke: BeutlTheme.attention.opacity(0.35))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
    }

    @ViewBuilder
    private var choices: some View {
        let primary = request.choices.first { Self.role($0.decision) == .primary }
        let others = request.choices.filter { $0.decision != primary?.decision }
        VStack(spacing: 8) {
            if let primary {
                button(primary, size: .regular)
            }
            if !others.isEmpty {
                ViewThatFits(in: .horizontal) {
                    EqualWidthRow(spacing: 8) {
                        ForEach(others, id: \.decision) { button($0, size: .medium) }
                    }
                    VStack(spacing: 8) {
                        ForEach(others, id: \.decision) { button($0, size: .medium) }
                    }
                }
            }
        }
    }

    private func button(_ choice: AgentPermissionRequest.Choice, size: BeutlButtonStyle.Size) -> some View {
        Button {
            chosen = choice.decision
            Task {
                await model.resolvePermission(request, decision: choice.decision)
                chosen = nil
            }
        } label: {
            BusyLabel(title: Self.label(choice), isBusy: chosen == choice.decision)
        }
        .buttonStyle(.beutl(Self.role(choice.decision), size: size, fills: true))
    }

    static func label(_ choice: AgentPermissionRequest.Choice) -> String {
        switch choice.decision {
        case "allowOnce": String(localized: "Allow once")
        case "allowAlways": String(localized: "Allow for session")
        case "rejectAlways": String(localized: "Always decline")
        default: String(localized: "Decline")
        }
    }

    static func role(_ decision: String) -> BeutlButtonStyle.Role {
        switch decision {
        case "allowOnce": .primary
        case "allowAlways": .secondary
        default: .destructive
        }
    }
}

/// The questions the turn waits on, in the composer's place: each with its header, its options as rows to choose, and
/// an answer of one's own; then Submit.
struct QuestionCard: View {
    let model: AgentThreadModel
    let request: AgentQuestionRequest
    @State private var selected: [String: Set<Int>] = [:]
    @State private var texts: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Eyebrow(
                    text: String(localized: "The agent asks"), symbol: "questionmark.bubble.fill",
                    tint: BeutlTheme.accentBright)
                Spacer()
                if request.questions.count > 1 {
                    Text("\(answeredCount) of \(request.questions.count) answered")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(BeutlTheme.textSecondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(request.questions, id: \.id) { question in
                        questionView(question)
                    }
                }
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .scrollBounceBehavior(.basedOnSize)
            Button { submit() } label: {
                BusyLabel(title: String(localized: "Send Answers"), isBusy: isSubmitting)
            }
            .buttonStyle(.beutl(isComplete ? .primary : .secondary, fills: true))
            .disabled(isSubmitting || !isComplete)
        }
        .padding(16)
        .beutlCard(
            radius: BeutlTheme.Radius.large,
            fill: LinearGradient(
                colors: [BeutlTheme.accent.opacity(0.12), BeutlTheme.surface],
                startPoint: .topLeading, endPoint: .bottom),
            stroke: BeutlTheme.accent.opacity(0.3))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
    }

    private func questionView(_ question: AgentQuestionRequest.Question) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.caption.weight(.bold))
                    .tracking(0.6)
                    .textCase(.uppercase)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            MarkdownView(question.text)
                .font(.headline)
                .foregroundStyle(BeutlTheme.textPrimary)
            VStack(spacing: 8) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                    optionRow(question, index: index, option: option)
                }
            }
            if question.allowsOther || question.options.isEmpty {
                Group {
                    if question.isSecret {
                        SecureField("Or type your own answer", text: binding(question.id))
                    } else {
                        TextField("Or type your own answer", text: binding(question.id), axis: .vertical)
                    }
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 48)
                .background(BeutlTheme.surfaceRaised, in: .rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: BeutlTheme.Radius.medium, style: .continuous)
                        .strokeBorder(BeutlTheme.border)
                }
            }
        }
        .disabled(isSubmitting)
    }

    private func optionRow(
        _ question: AgentQuestionRequest.Question, index: Int, option: AgentQuestionRequest.Option
    ) -> some View {
        let isOn = selected[question.id, default: []].contains(index)
        return Button {
            var set = question.multiSelect ? selected[question.id, default: []] : []
            if isOn { set.remove(index) } else { set.insert(index) }
            selected[question.id] = set
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: question.multiSelect
                      ? (isOn ? "checkmark.square.fill" : "square")
                      : (isOn ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isOn ? BeutlTheme.accentBright : BeutlTheme.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BeutlTheme.textPrimary)
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(BeutlTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                isOn ? BeutlTheme.accent.opacity(0.16) : BeutlTheme.surfaceRaised,
                in: .rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BeutlTheme.Radius.medium, style: .continuous)
                    .strokeBorder(isOn ? BeutlTheme.accent : BeutlTheme.border, lineWidth: isOn ? 1.5 : 1)
            }
            .contentShape(.rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.2), value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var isSubmitting: Bool { model.respondingRequestId == request.requestId }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { texts[id, default: ""] }, set: { texts[id] = $0 })
    }

    private var answeredCount: Int {
        request.questions.count { !answers(for: $0).isEmpty }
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
