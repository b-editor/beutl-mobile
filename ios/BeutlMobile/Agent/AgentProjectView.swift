import SwiftUI

/// What a project's screen shows: its agent or its preview.
enum ProjectMode: String, Hashable, CaseIterable {
    case agent
    case preview
}

/// How a project's screen is laid out for its size class, and the stream quality it asks for.
enum AgentProjectLayout {
    /// On iPad (regular width) the agent and the preview sit side by side, with no switching gesture.
    static func isSplit(_ sizeClass: UserInterfaceSizeClass?) -> Bool {
        sizeClass == .regular
    }

    /// The preview is shown in split layout, so the stream runs at full quality there.
    static func usesFullPreviewQuality(isSplit: Bool, mode: ProjectMode) -> Bool {
        isSplit || mode == .preview
    }

    static func previewQuality(isSplit: Bool, mode: ProjectMode) -> RemotePreviewQuality {
        usesFullPreviewQuality(isSplit: isSplit, mode: mode) ? .full : .background
    }
}

/// A project's screen: the agent (one of its threads over the project's picture) or the preview, switched by swiping
/// or with the segmented control in the navigation bar. The project stays open on the desktop across both.
///
/// The switch is the concept mock's transition (``ProjectSwitchTransition``): one progress value moves the project's
/// picture from behind the agent to the player's frame while the agent slides out and the preview slides in. A swipe
/// follows the finger and settles by velocity or by the nearer end; the control plays the same settle.
///
/// The preview stays laid out beside the agent with a model that runs while the screen is open in the foreground:
/// its stream feeds the shared blurred backdrop behind the agent and the player on the preview, at the desktop's
/// `background` quality on the agent and `full` on the preview. Swiping or the control switches quality as it
/// commits; closing the project or sending the app to the background closes the stream.
///
/// On the agent, the navigation bar shows the thread's title; tapping it opens a menu of the project's threads and
/// "New Thread", which switches the thread in place. On the preview, it shows the scene, and its menu the project's
/// scenes. On iPad the agent and the preview sit side by side: the bar shows the thread's title and a combined menu
/// of threads and scenes, the preview has no separate composer beside the agent's, and the stream runs at full
/// quality for the visible preview.
struct AgentProjectView: View {
    let project: RemoteProject
    /// The desktop is offline: cached projects and conversations are shown read-only.
    let isReadOnly: Bool
    @State private var model: AgentProjectModel
    /// The screen committed to: it runs the preview and names the bar.
    @State private var mode: ProjectMode
    /// 0 on the agent, 1 on the preview, in between while switching.
    @State private var progress: Double
    /// The progress when the current swipe began; nil when no swipe is under way.
    @State private var swipeBase: Double?
    /// The preview's model; it runs while the project is open in the foreground.
    @State private var preview: PreviewModel
    @State private var exportModel: AgentExportModel
    @State private var showExportSheet = false
    @State private var annotation = PreviewFrameAnnotation()
    @State private var size: CGSize = .zero
    /// The player's frame in global coordinates where it rests, unmoved by the preview's slide.
    @State private var playerFrame: CGRect?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// Not state: the list hands over a new source when the project's thumbnail version changes.
    private let backdrop: any AgentBackdropSource
    private let startsFullScreen: Bool
    /// Fake data only: holds the transition at this progress, for screenshots.
    private let frozenProgress: Double?

    init(
        project: RemoteProject, source: any AgentSource, backdrop: any AgentBackdropSource, threadId: String? = nil,
        previewSource: any PreviewSource = EmptyPreviewSource(), mode: ProjectMode = .agent,
        startsFullScreen: Bool = false, frozenProgress: Double? = nil, isReadOnly: Bool = false
    ) {
        self.project = project
        self.isReadOnly = isReadOnly
        _model = State(initialValue: AgentProjectModel(projectId: project.id, source: source, threadId: threadId))
        let mode = frozenProgress.map { ProjectSwitchTransition.settledMode(progress: $0, velocity: 0) } ?? mode
        _mode = State(initialValue: mode)
        _progress = State(initialValue: frozenProgress ?? ProjectSwitchTransition.progress(of: mode))
        _preview = State(initialValue: PreviewModel(
            projectId: project.id, source: previewSource, quality: mode == .preview ? .full : .background))
        _exportModel = State(initialValue: AgentExportModel(projectId: project.id, source: source))
        self.backdrop = backdrop
        self.startsFullScreen = startsFullScreen && mode == .preview
        self.frozenProgress = frozenProgress
    }

    private var isSplit: Bool { AgentProjectLayout.isSplit(sizeClass) }

    /// Whether the preview's stream should run: while the project is open and the app is in the foreground.
    private var previewRuns: Bool {
        scenePhase != .background && model.loadState == .loaded && !isReadOnly
    }

    /// The quality the preview's stream should ask for: full while the preview is visible (including the iPad split).
    private var previewNeedsFullQuality: Bool {
        AgentProjectLayout.usesFullPreviewQuality(isSplit: isSplit, mode: mode)
    }

    /// The screen the control shows as chosen: the one the transition is nearer.
    private var shownMode: ProjectMode { progress >= 0.5 ? .preview : .agent }

    var body: some View {
        Group {
            switch model.loadState {
            case .loading:
                ProgressView()
                    .controlSize(.large)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Can't Open the Project", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task { await model.open() }
                    }
                    .buttonStyle(.glassProminent)
                }
            case .loaded:
                if isSplit {
                    splitLayout
                } else {
                    swipeLayout
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // Sideways only: the screens slide out of the pane, but scroll under the bars.
        .clipShape(HorizontalClip())
        // The whole screen takes the swipe, empty space included, as the mock's does.
        .contentShape(Rectangle())
        .background {
            if !isSplit {
                AgentBackdropView(
                    source: backdrop, liveImage: preview.liveFrame, progress: progress, player: playerFrame,
                    reduceMotion: reduceMotion)
            }
        }
        .gesture(ProjectSwipeGesture(
            from: mode, isEnabled: !isSplit && model.loadState == .loaded && frozenProgress == nil,
            onBegan: { swipeBase = progress },
            onChanged: { translation in
                guard let swipeBase else { return }
                progress = ProjectSwitchTransition.progress(
                    from: swipeBase, translation: translation, width: size.width)
            },
            onEnded: { _, velocity in
                guard swipeBase != nil else { return }
                swipeBase = nil
                settle(on: ProjectSwitchTransition.settledMode(progress: progress, velocity: velocity))
            }))
        .navigationTitle(title)
        .navigationSubtitle(isSplit || mode == .preview || model.selection != nil ? project.name : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            if model.loadState == .loaded {
                if isSplit {
                    splitMenu
                } else {
                    switch mode {
                    case .agent: threadMenu
                    case .preview: sceneMenu
                    }
                }
            }
        }
        .toolbar {
            if !isSplit {
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("View", selection: Binding(get: { shownMode }, set: { settle(on: $0) })) {
                        Text("Agent").tag(ProjectMode.agent)
                        Text("Preview").tag(ProjectMode.preview)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                // The segmented control is its own capsule; a glass one around it would double its edge.
                .sharedBackgroundVisibility(.hidden)
            }
            // On a phone the bar has no room beside the switch: New Thread stays in the title menu.
            if isSplit {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                        .disabled(model.loadState != .loaded || model.selection == .newThread || isReadOnly)
                }
            }
        }
        .task { await model.run() }
        // The stream runs while the project is open in the foreground, on the agent screen too; its frames fill
        // the blurred backdrop and continue into the preview when swiping.
        .task(id: previewRuns) {
            guard previewRuns else { return }
            await preview.run()
        }
        .onChange(of: previewNeedsFullQuality, initial: true) { _, full in
            Task { await preview.setQuality(full ? .full : .background) }
        }
        .sheet(isPresented: $showExportSheet) {
            AgentExportSheet(model: exportModel)
        }
    }

    /// The phone layout: one pane showing the agent or the preview, with the shared-picture transition.
    private var swipeLayout: some View {
        let values = ProjectSwitchTransition.values(
            progress: progress, size: size, player: .zero, reduceMotion: reduceMotion)
        return ZStack {
            agentContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(x: values.agentOffset)
                .opacity(values.agentOpacity)
                .allowsHitTesting(mode == .agent && swipeBase == nil)
                .accessibilityHidden(mode != .agent)
            PreviewView(
                model: preview, isActive: mode == .preview, liveOpacity: values.liveOpacity,
                startsFullScreen: startsFullScreen,
                onPlayerFrame: { frame in
                    // The frame moves with the slide; where it rests is the same at any progress.
                    let rest = frame.offsetBy(dx: -values.previewOffset, dy: 0)
                    if playerFrame.map({ !Self.isClose($0, rest) }) ?? true { playerFrame = rest }
                }, isOffline: isReadOnly, annotation: annotation,
                onAnnotate: isReadOnly ? nil : { beginAnnotation() },
                onAnnotationDone: { attachment in finishAnnotation(attachment) }
            ) {
                // Sending switches to the agent with the same settle as the switch, to show the message and reply.
                if isReadOnly {
                    StatusCapsule(
                        text: String(localized: "Desktop is offline. Preview is unavailable."),
                        symbol: "moon.zzz")
                        .frame(maxWidth: sizeClass == .regular ? 960 : .infinity)
                        .frame(maxWidth: .infinity)
                } else {
                    PreviewAgentComposer(project: model) { settle(on: .agent) }
                        .frame(maxWidth: sizeClass == .regular ? 960 : .infinity)
                        .frame(maxWidth: .infinity)
                }
            }
                .id(ObjectIdentifier(preview))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .offset(x: values.previewOffset)
                .opacity(values.previewOpacity)
                .allowsHitTesting(mode == .preview && swipeBase == nil)
                .accessibilityHidden(mode != .preview)
        }
    }

    /// The iPad layout: the agent and the preview side by side, both live at once.
    private var splitLayout: some View {
        HStack(spacing: 0) {
            agentContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    AgentBackdropView(
                        source: backdrop, liveImage: preview.liveFrame, progress: 0, player: nil,
                        reduceMotion: reduceMotion)
                }
                .clipped()
            Rectangle().fill(BeutlTheme.stroke).frame(width: 1)
            PreviewView(
                model: preview, isActive: true, liveOpacity: 1, startsFullScreen: startsFullScreen,
                showsComposer: false, isOffline: isReadOnly, annotation: annotation,
                onAnnotate: isReadOnly ? nil : { beginAnnotation() },
                onAnnotationDone: { attachment in finishAnnotation(attachment) }
            ) {
                EmptyView()
            }
                .id(ObjectIdentifier(preview))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color.black)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Whether two frames differ by less than a point, as rounding in the slide's offset does.
    private static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5
            && abs(a.height - b.height) < 0.5
    }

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

    private func beginAnnotation() {
        Task {
            guard let captured = await preview.captureFrameForAnnotation() else { return }
            annotation.start(image: captured.image, time: captured.time, sceneSize: sceneSize)
        }
    }

    private func finishAnnotation(_ attachment: RemoteFrameAttachment?) {
        guard let attachment else { return }
        annotation.isEditing = false
        model.composerFrame = attachment
    }

    /// Plays the settle to `target`. Going to the preview commits at once, so its stream starts during the settle;
    /// going back to the agent commits when the settle ends, so a swipe caught and taken back keeps the stream.
    private func settle(on target: ProjectMode) {
        let end = ProjectSwitchTransition.progress(of: target)
        if target == .preview { mode = .preview }
        withAnimation(ProjectSwitchTransition.animation) {
            progress = end
        } completion: {
            guard target == .agent, progress == 0, swipeBase == nil, mode == .preview else { return }
            mode = .agent
        }
    }

    @ViewBuilder
    private var agentContent: some View {
        switch model.selection {
        case .thread(let id):
            AgentThreadView(
                model: model.threadModel(for: id), threadModelName: model.thread(id)?.model,
                threadProviderId: model.thread(id)?.provider, isReadOnly: isReadOnly)
                .environment(\.agentFrameRate, projectFrameRate)
                .id(id)
        case .newThread:
            if isReadOnly {
                ContentUnavailableView(
                    "No Saved Threads", systemImage: "moon.zzz",
                    description: Text("This project’s threads will appear when the desktop is back."))
            } else if let draft = model.newThread {
                AgentNewThreadView(model: draft, project: model) { [weak draft] id in
                    // Only while this draft is still the one shown: a later draft keeps its unsent text.
                    if let draft, model.newThread === draft { model.select(threadId: id) }
                }
                    .id(ObjectIdentifier(draft))
            }
        case nil:
            Color.clear
        }
    }

    private var projectFrameRate: PreviewFrameRate {
        let scenes = model.opened?.scenes ?? []
        let scene = scenes.first { $0.path == model.opened?.previewScene } ?? scenes.first
        return PreviewFrameRate(scene?.frameRate ?? "30/1")
    }

    private var title: String {
        if !isSplit, mode == .preview {
            if let scene = preview.playback?.scene {
                return model.opened?.scenes.first { $0.path == scene }?.name ?? PreviewSceneName.of(scene)
            }
            return project.name
        }
        return switch model.selection {
        case .thread(let id): model.thread(id).map { AgentThreadRow(thread: $0).title } ?? String(localized: "New Thread")
        case .newThread: String(localized: "New Thread")
        case nil: project.name
        }
    }

    /// The project's scenes for a title menu, the one played checked.
    @ViewBuilder
    private var sceneRows: some View {
        if let scenes = model.opened?.scenes {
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

    /// The preview's title menu: the project's scenes.
    @ViewBuilder
    private var sceneMenu: some View {
        if let scenes = model.opened?.scenes, !scenes.isEmpty {
            Section("Scenes") {
                sceneRows
            }
        }
        exportMenuSection
    }

    @ViewBuilder
    private var exportMenuSection: some View {
        Section {
            Button("Export Video", systemImage: "square.and.arrow.up") {
                if !exportModel.isActive {
                    exportModel.start(scene: preview.playback?.scene ?? model.opened?.previewScene)
                }
                showExportSheet = true
            }
            .disabled(isReadOnly)
        }
    }

    /// The threads as the desktop lists them, the one shown checked.
    @ViewBuilder
    private var threadRows: some View {
        // Toggles, not a picker: a menu's picker drops each option's subtitle, which says the thread's state.
        ForEach(model.threads, id: \.id) { thread in
            let row = AgentThreadRow(thread: thread)
            Toggle(isOn: Binding(
                get: { model.selectedThreadId == row.id },
                set: { _ in model.select(threadId: row.id) }
            )) {
                Text(row.title)
                row.menuSubtitle
            }
        }
    }

    /// The title menu: "New Thread", then the threads as the desktop lists them, the one shown checked.
    @ViewBuilder
    private var threadMenu: some View {
        Section {
            Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                .disabled(isReadOnly)
        }
        exportMenuSection
        Section {
            threadRows
        }
        if model.hasMoreThreads {
            Section {
                Text("Older threads are on the desktop.")
            }
        }
    }

    /// The title menu beside the preview on iPad: threads and scenes together, since both panes are visible.
    @ViewBuilder
    private var splitMenu: some View {
        Section {
            Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                .disabled(isReadOnly)
        }
        exportMenuSection
        Section("Threads") {
            threadRows
        }
        if model.hasMoreThreads {
            Section {
                Text("Older threads are on the desktop.")
            }
        }
        if let scenes = model.opened?.scenes, !scenes.isEmpty {
            Section("Scenes") {
                sceneRows
            }
        }
    }
}

extension AgentThreadRow {
    /// The thread's state, else its latest activity, under its title in the title menu. A plain `Text`: a menu shows
    /// an item's second text as its subtitle only when it is one.
    var menuSubtitle: Text {
        switch badge {
        case .needsApproval: return Text("Approval")
        case .working: return Text("Working")
        case .idle:
            if isUnread { return Text("Done") }
            if let lastActivity {
                return Text(lastActivity, format: .relative(presentation: .named, unitsStyle: .abbreviated))
            }
            return Text(providerLine)
        }
    }
}

/// Clips sideways only, so content still reaches under the bars.
private struct HorizontalClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -10_000))
    }
}
