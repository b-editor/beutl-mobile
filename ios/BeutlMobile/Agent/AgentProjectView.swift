import SwiftUI

/// The screen a send from the full preview shows next: the agent's conversation once the message is sent, so its reply
/// can be watched, or the preview when the desktop refused it.
enum ProjectMode: String, Hashable, CaseIterable {
    case agent
    case preview
}

/// How a project's screen is laid out for the room it has.
enum AgentProjectLayout {
    /// The narrowest screen that fits the conversation and the full preview side by side.
    static let minSplitWidth: CGFloat = 720

    /// The agent and the preview side by side, with no stage, once the screen is wide enough for both: an iPad in
    /// landscape or without its sidebar, or a phone held sideways. Narrower, as an iPad in portrait beside the
    /// sidebar, the stage sits over the conversation as on a phone held upright.
    static func isSplit(width: CGFloat) -> Bool {
        width >= minSplitWidth
    }
}

/// A project's screen: the project's live picture on a stage, with the agent's conversation under it.
///
/// The stage is the desktop's stream of the project (its thumbnail until the first frame), so the user sees the edits
/// they ask for happen. It folds into a bar while the keyboard is up or when pushed up, and tapping it opens the full
/// preview, which zooms out of it, with the transport, the timeline overview and a composer of its own.
///
/// The title names the thread shown; tapping it lists the project's threads to switch to or start one. Where the
/// screen is wide enough, as on an iPad in landscape or a phone held sideways, the conversation and the full preview
/// sit side by side instead.
///
/// The project stays open on the desktop while the screen is shown, and its stream runs while the app is in the
/// foreground.
struct AgentProjectView: View {
    let project: RemoteProject
    /// The desktop is offline: cached projects and conversations are shown read-only.
    let isReadOnly: Bool
    @State private var model: AgentProjectModel
    /// The preview's model; it runs while the project is open in the foreground.
    @State private var preview: PreviewModel
    @State private var network = NetworkCost()
    @State private var exportModel: AgentExportModel
    @State private var annotation = PreviewFrameAnnotation()
    /// The size the user chose for the stage; the keyboard folds it for as long as it is up.
    @State private var stageSize: StageSize
    @State private var isKeyboardShown = false
    @State private var showsPreview: Bool
    @State private var showsThreads = false
    @State private var showsExport = false
    /// The annotation began from the conversation's composer, so finishing it goes back there.
    @State private var annotationReturnsToConversation = false
    /// Counts the frame captures asked for, so that one finishing after its preview closed is dropped.
    @State private var annotationAttempt = 0
    @State private var size: CGSize = .zero
    @Namespace private var stageNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// Not state: the list hands over a new source when the project's thumbnail version changes.
    private let backdrop: any AgentBackdropSource
    private let startsFullScreen: Bool

    init(
        project: RemoteProject, source: any AgentSource, backdrop: any AgentBackdropSource, threadId: String? = nil,
        previewSource: any PreviewSource = EmptyPreviewSource(), opensPreview: Bool = false,
        startsFullScreen: Bool = false, isReadOnly: Bool = false
    ) {
        self.project = project
        self.isReadOnly = isReadOnly
        _model = State(initialValue: AgentProjectModel(projectId: project.id, source: source, threadId: threadId))
        _preview = State(initialValue: PreviewModel(projectId: project.id, source: previewSource))
        _exportModel = State(initialValue: AgentExportModel(projectId: project.id, source: source))
        _stageSize = State(initialValue: FakeData.startsWithMiniStage ? .mini : .regular)
        _showsPreview = State(initialValue: opensPreview)
        self.backdrop = backdrop
        self.startsFullScreen = startsFullScreen && opensPreview
    }

    private var isSplit: Bool { AgentProjectLayout.isSplit(width: size.width) }

    /// Whether the preview's stream should run: while the project is open and the app is in the foreground.
    private var previewRuns: Bool {
        scenePhase != .background && model.loadState == .loaded && !isReadOnly
    }

    /// The stage's size on screen: folded while the keyboard is up.
    private var shownStageSize: StageSize { isKeyboardShown ? .mini : stageSize }

    var body: some View {
        Group {
            switch model.loadState {
            case .loading:
                ProgressView()
                    .controlSize(.large)
            case .failed(let message):
                EmptyStateView(
                    symbol: "exclamationmark.triangle", title: String(localized: "Can't Open the Project"),
                    message: message, tint: BeutlTheme.attention
                ) {
                    Button("Try Again") {
                        Task { await model.open() }
                    }
                    .buttonStyle(.beutl())
                }
            case .loaded:
                if isSplit {
                    splitLayout
                } else {
                    stackLayout
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .background {
            AmbientBackdrop(source: backdrop, liveImage: preview.liveFrame)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .title) {
                ThreadTitleButton(
                    title: title, project: project.name, state: selectedThreadState,
                    isEnabled: model.loadState == .loaded
                ) { showsThreads = true }
            }
            if isSplit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                        .disabled(model.loadState != .loaded || model.selection == .newThread || isReadOnly)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    PreviewMuteButton(model: preview)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu
            }
        }
        .task { await model.run() }
        // The stream runs while the project is open in the foreground; the stage and the light behind the screen
        // show its frames.
        .task(id: previewRuns) {
            guard previewRuns else { return }
            await preview.run()
        }
        .task { await network.follow() }
        .onChange(of: network.isMetered, initial: true) { preview.isMetered = $1 }
        .onChange(of: model.agentWorks, initial: true) { preview.agentWorks = $1 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : BeutlTheme.morph) { isKeyboardShown = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : BeutlTheme.morph) { isKeyboardShown = false }
        }
        .sheet(isPresented: $showsThreads) {
            ThreadListSheet(model: model, isReadOnly: isReadOnly)
        }
        .sheet(isPresented: $showsExport) {
            AgentExportSheet(model: exportModel)
        }
        .fullScreenCover(isPresented: $showsPreview, onDismiss: previewClosed) {
            ProjectPreviewCover(
                project: project, model: model, preview: preview, exportModel: exportModel,
                still: preview.liveFrame ?? backdrop.image, annotation: annotation, isReadOnly: isReadOnly,
                startsFullScreen: startsFullScreen,
                onAnnotate: { beginAnnotation() },
                onAnnotationDone: { finishAnnotation($0) },
                onAnnotationCancelled: { cancelAnnotation() })
                .navigationTransition(.zoom(sourceID: StageID.stage, in: stageNamespace))
        }
    }

    // MARK: Layouts

    /// The phone held upright: the stage over the conversation.
    private var stackLayout: some View {
        let width = max(0, size.width - ProjectStageLayout.margin * 2)
        let regularHeight = ProjectStageLayout.regularHeight(
            width: width, screenHeight: size.height, aspectRatio: stageAspectRatio)
        return VStack(spacing: 0) {
            ProjectStage(
                preview: preview, backdrop: backdrop, size: shownStageSize, aspectRatio: stageAspectRatio,
                isOffline: isReadOnly,
                onExpand: { showsPreview = true },
                onResize: { next in
                    withAnimation(reduceMotion ? .easeOut(duration: 0.2) : BeutlTheme.morph) { stageSize = next }
                },
                regularHeight: regularHeight)
                .matchedTransitionSource(id: StageID.stage, in: stageNamespace)
                .padding(.horizontal, ProjectStageLayout.margin)
                .padding(.top, 6)
                .padding(.bottom, 4)
            // A refused play, pause or scene switch from the stage or the menu says why, folded or not.
            PreviewActionError(model: preview)
                .padding(.horizontal, ProjectStageLayout.margin)
                .padding(.bottom, 4)
            agentContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(BeutlTheme.appear, value: preview.actionError)
    }

    /// An iPad, or a phone held sideways: the conversation and the full preview side by side, both live at once.
    private var splitLayout: some View {
        HStack(spacing: 0) {
            agentContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(BeutlTheme.stroke)
                .frame(width: 1)
                .ignoresSafeArea(edges: .bottom)
            PreviewView(
                model: preview, still: preview.liveFrame ?? backdrop.image, startsFullScreen: startsFullScreen,
                showsComposer: false, isOffline: isReadOnly, annotation: annotation,
                onAnnotate: isReadOnly ? nil : { beginAnnotation() },
                onAnnotationDone: { finishAnnotation($0) }
            ) {
                EmptyView()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(BeutlTheme.background.opacity(0.6))
        }
    }

    @ViewBuilder
    private var agentContent: some View {
        switch model.selection {
        case .thread(let id):
            AgentThreadView(
                model: model.threadModel(for: id), threadModelName: model.thread(id)?.model,
                threadProviderId: model.thread(id)?.provider, isReadOnly: isReadOnly,
                onMarkFrame: canMarkFrame ? { markFrameFromConversation() } : nil)
                .environment(\.agentFrameRate, projectFrameRate)
                .id(id)
        case .newThread:
            if isReadOnly {
                EmptyStateView(
                    symbol: "moon.zzz", title: String(localized: "No Saved Threads"),
                    message: String(localized: "This project’s threads will appear when the desktop is back."))
            } else if let draft = model.newThread {
                AgentNewThreadView(
                    model: draft, project: model,
                    onMarkFrame: canMarkFrame ? { markFrameFromConversation() } : nil
                ) { [weak draft] id in
                    // Only while this draft is still the one shown: a later draft keeps its unsent text.
                    if let draft, model.newThread === draft { model.select(threadId: id) }
                }
                .id(ObjectIdentifier(draft))
            }
        case nil:
            Color.clear
        }
    }

    // MARK: Toolbar

    /// The thread's state for the title: whether its agent works or waits.
    private var selectedThreadState: ProjectRow.Badge? {
        guard let id = model.selectedThreadId, let thread = model.thread(id) else { return nil }
        return AgentThreadRow(thread: thread).badge
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                    .disabled(model.loadState != .loaded || isReadOnly)
                Button("Threads", systemImage: "list.bullet") { showsThreads = true }
                    .disabled(model.loadState != .loaded)
            }
            Section {
                if !isSplit {
                    Button("Open Preview", systemImage: "play.rectangle") { showsPreview = true }
                        .disabled(model.loadState != .loaded)
                }
                if let scenes = model.opened?.scenes, scenes.count > 1 {
                    Menu("Scene", systemImage: "film.stack") {
                        SceneToggles(scenes: scenes, preview: preview)
                    }
                }
                Button("Export Video", systemImage: "square.and.arrow.up") { startExport() }
                    .disabled(isReadOnly || model.loadState != .loaded)
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    /// Exports the scene played now, or shows the export still running. A finished or failed export gives way to a
    /// new one, as the project may have changed since.
    private func startExport() {
        exportModel.start(scene: preview.playback?.scene ?? model.opened?.previewScene)
        showsExport = true
    }

    // MARK: Frame annotation

    /// Marking a frame needs the stream's picture.
    private var canMarkFrame: Bool { !isReadOnly && preview.stream == .live && preview.liveFrame != nil }

    private var sceneSize: CGSize {
        if let playback = preview.playback,
           let scene = model.opened?.scenes.first(where: { $0.path == playback.scene }) {
            return CGSize(width: CGFloat(scene.width), height: CGFloat(scene.height))
        }
        if let full = preview.playback?.resolutions.first(where: { $0.resolution == .full }) {
            return CGSize(width: CGFloat(full.width), height: CGFloat(full.height))
        }
        if let scene = project.scene {
            return CGSize(width: CGFloat(scene.width), height: CGFloat(scene.height))
        }
        return .zero
    }

    /// From the conversation's composer: freezes the frame, then on a phone opens the full preview to mark it, coming
    /// back once the frame is attached or the marking cancelled. A frame that cannot be captured leaves the
    /// conversation in place, with the reason under the stage when the desktop gave one.
    private func markFrameFromConversation() {
        beginAnnotation {
            guard !isSplit else { return }
            annotationReturnsToConversation = true
            showsPreview = true
        }
    }

    /// Pauses on the shown frame and opens the editor on it, then calls `onStarted`.
    private func beginAnnotation(onStarted: @escaping () -> Void = {}) {
        annotationAttempt += 1
        let attempt = annotationAttempt
        Task {
            guard let captured = await preview.captureFrameForAnnotation(), attempt == annotationAttempt else { return }
            annotation.start(image: captured.image, time: captured.time, sceneSize: sceneSize)
            onStarted()
        }
    }

    /// The full preview closed, by its Close button or after attaching: marking left open there ends, and a capture
    /// still on its way is dropped, so the editor does not come back on its own.
    private func previewClosed() {
        annotationAttempt += 1
        annotationReturnsToConversation = false
        if annotation.isEditing { annotation.cancel() }
    }

    private func finishAnnotation(_ attachment: RemoteFrameAttachment?) {
        guard let attachment else { return }
        annotation.isEditing = false
        model.composerFrame = attachment
        if annotationReturnsToConversation {
            annotationReturnsToConversation = false
            showsPreview = false
        }
    }

    private func cancelAnnotation() {
        if annotationReturnsToConversation {
            annotationReturnsToConversation = false
            showsPreview = false
        }
    }

    // MARK: Values

    /// The scene's aspect ratio for the stage: the playback's once it arrives, before it the project's scene from the
    /// list, so a tall project's stage has its height from the start.
    private var stageAspectRatio: Double {
        if preview.playback == nil, let scene = project.scene, scene.width > 0, scene.height > 0 {
            return Double(scene.width) / Double(scene.height)
        }
        return preview.aspectRatio
    }

    private var projectFrameRate: PreviewFrameRate {
        let scenes = model.opened?.scenes ?? []
        let scene = scenes.first { $0.path == model.opened?.previewScene } ?? scenes.first
        return PreviewFrameRate(scene?.frameRate ?? "30/1")
    }

    private var title: String {
        switch model.selection {
        case .thread(let id): model.thread(id).map { AgentThreadRow(thread: $0).title } ?? String(localized: "New Thread")
        case .newThread: String(localized: "New Thread")
        case nil: project.name
        }
    }
}

/// The identifiers the stage's zoom into the full preview pairs.
private enum StageID: Hashable {
    case stage
}

/// The title: the thread shown over the project's name, with the thread's state. Tapping it lists the threads.
private struct ThreadTitleButton: View {
    let title: String
    let project: String
    let state: ProjectRow.Badge?
    var isEnabled = true
    let action: () -> Void
    /// A phone held sideways has a short bar: the thread's title alone fits it.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                switch state {
                case .working:
                    PulseDot(color: BeutlTheme.working, size: 7)
                case .needsApproval:
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(BeutlTheme.attention)
                case .idle, nil:
                    EmptyView()
                }
                VStack(spacing: 0) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .lineLimit(1)
                    if verticalSizeClass != .compact {
                        Text(project)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(BeutlTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            .padding(.horizontal, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(Text("\(title), \(project)"))
        .accessibilityHint("Shows the project's threads")
    }
}

/// The project's scenes as toggles, the one played checked.
private struct SceneToggles: View {
    let scenes: [RemoteSceneInfo]
    let preview: PreviewModel

    var body: some View {
        ForEach(scenes, id: \.path) { scene in
            Toggle(isOn: Binding(
                get: { preview.playback?.scene == scene.path },
                set: { _ in Task { await preview.selectScene(scene.path) } }
            )) {
                Text(scene.name)
                Text(verbatim: "\(scene.width) × \(scene.height)")
            }
        }
    }
}

/// The full preview over the conversation on a phone, zoomed out of the stage: the player and its controls, the
/// timeline overview and the agent's composer. Sending closes it to show the message and the reply.
private struct ProjectPreviewCover: View {
    let project: RemoteProject
    let model: AgentProjectModel
    let preview: PreviewModel
    let exportModel: AgentExportModel
    let still: UIImage?
    let annotation: PreviewFrameAnnotation
    let isReadOnly: Bool
    let startsFullScreen: Bool
    let onAnnotate: () -> Void
    let onAnnotationDone: (RemoteFrameAttachment?) -> Void
    let onAnnotationCancelled: () -> Void
    @State private var showsExport = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PreviewView(
                model: preview, still: still, startsFullScreen: startsFullScreen, isOffline: isReadOnly,
                annotation: annotation, onAnnotate: isReadOnly ? nil : onAnnotate,
                onAnnotationDone: onAnnotationDone
            ) {
                if isReadOnly {
                    StatusCapsule(
                        text: String(localized: "Desktop is offline. Preview is unavailable."), symbol: "moon.zzz")
                } else {
                    PreviewAgentComposer(project: model) { dismiss() }
                }
            }
            .background(BeutlTheme.background)
            .navigationTitle(sceneName)
            .navigationSubtitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                if let scenes = model.opened?.scenes, scenes.count > 1 {
                    Section("Scenes") {
                        SceneToggles(scenes: scenes, preview: preview)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "chevron.down") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PreviewMuteButton(model: preview)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Export Video", systemImage: "square.and.arrow.up") {
                        // A running export is shown again; otherwise the scene played now is exported anew.
                        exportModel.start(scene: preview.playback?.scene ?? model.opened?.previewScene)
                        showsExport = true
                    }
                    .disabled(isReadOnly)
                }
            }
            .sheet(isPresented: $showsExport) {
                AgentExportSheet(model: exportModel)
            }
            // Dragging on the frozen frame marks an area; it must not pull the preview closed.
            .interactiveDismissDisabled(annotation.isEditing)
            .onChange(of: annotation.isEditing) { wasEditing, isEditing in
                // Cancelled from the editor, not finished with an attachment.
                if wasEditing, !isEditing, annotation.image == nil { onAnnotationCancelled() }
            }
        }
        .preferredColorScheme(.dark)
        .tint(BeutlTheme.accent)
    }

    private var sceneName: String {
        if let scene = preview.playback?.scene {
            return model.opened?.scenes.first { $0.path == scene }?.name ?? PreviewSceneName.of(scene)
        }
        return String(localized: "Preview")
    }
}
