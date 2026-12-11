import SwiftUI

/// What a project's screen shows: its agent or its preview.
enum ProjectMode: String, Hashable, CaseIterable {
    case agent
    case preview
}

/// A project's screen: the agent (one of its threads over the project's picture) or the preview, switched with the
/// segmented control in the navigation bar. The project stays open on the desktop across both.
///
/// On the agent, the navigation bar shows the thread's title; tapping it opens a menu of the project's threads and
/// "New Thread", which switches the thread in place. On the preview, it shows the scene, and its menu the project's
/// scenes.
struct AgentProjectView: View {
    let project: RemoteProject
    @State private var model: AgentProjectModel
    @State private var mode: ProjectMode
    /// The preview's model while the preview is shown; a new one, with a new stream, each time it is.
    @State private var preview: PreviewModel?
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Not state: the list hands over a new source when the project's thumbnail version changes.
    private let backdrop: any AgentBackdropSource
    private let previewSource: any PreviewSource
    private let startsFullScreen: Bool

    init(
        project: RemoteProject, source: any AgentSource, backdrop: any AgentBackdropSource, threadId: String? = nil,
        previewSource: any PreviewSource = EmptyPreviewSource(), mode: ProjectMode = .agent,
        startsFullScreen: Bool = false
    ) {
        self.project = project
        _model = State(initialValue: AgentProjectModel(projectId: project.id, source: source, threadId: threadId))
        _mode = State(initialValue: mode)
        self.backdrop = backdrop
        self.previewSource = previewSource
        self.startsFullScreen = startsFullScreen
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { AgentBackdropView(source: backdrop, isCleared: mode == .preview) }
            .navigationTitle(title)
            .navigationSubtitle(mode == .preview || model.selection != nil ? project.name : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                if model.loadState == .loaded {
                    switch mode {
                    case .agent: threadMenu
                    case .preview: sceneMenu
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("View", selection: $mode) {
                        Text("Agent").tag(ProjectMode.agent)
                        Text("Preview").tag(ProjectMode.preview)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                // The segmented control is its own capsule; a glass one around it would double its edge.
                .sharedBackgroundVisibility(.hidden)
                // On a phone the bar has no room beside the switch: New Thread stays in the title menu.
                if mode == .agent, sizeClass == .regular {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                            .disabled(model.loadState != .loaded || model.selection == .newThread)
                    }
                }
            }
            .onChange(of: mode, initial: true) { _, mode in
                preview = mode == .preview ? PreviewModel(projectId: project.id, source: previewSource) : nil
            }
            .task { await model.run() }
    }

    @ViewBuilder
    private var content: some View {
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
        case .loaded where mode == .preview:
            if let preview {
                PreviewView(model: preview, startsFullScreen: startsFullScreen)
                    .id(ObjectIdentifier(preview))
            }
        case .loaded:
            switch model.selection {
            case .thread(let id):
                AgentThreadView(
                    model: model.threadModel(for: id), threadModelName: model.thread(id)?.model,
                    threadProviderId: model.thread(id)?.provider)
                    .id(id)
            case .newThread:
                if let draft = model.newThread {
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
    }

    private var title: String {
        if mode == .preview {
            if let scene = preview?.playback?.scene {
                return model.opened?.scenes.first { $0.path == scene }?.name ?? PreviewInfoLine.sceneName(scene)
            }
            return project.name
        }
        return switch model.selection {
        case .thread(let id): model.thread(id).map { AgentThreadRow(thread: $0).title } ?? String(localized: "New Thread")
        case .newThread: String(localized: "New Thread")
        case nil: project.name
        }
    }

    /// The preview's title menu: the project's scenes, the one played checked.
    @ViewBuilder
    private var sceneMenu: some View {
        if let scenes = model.opened?.scenes, !scenes.isEmpty {
            Section("Scenes") {
                ForEach(scenes, id: \.path) { scene in
                    Toggle(isOn: Binding(
                        get: { preview?.playback?.scene == scene.path },
                        set: { _ in Task { await preview?.selectScene(scene.path) } }
                    )) {
                        Text(scene.name)
                        Text(verbatim: "\(scene.width) × \(scene.height)")
                    }
                }
            }
        }
    }

    /// The title menu: "New Thread", then the threads as the desktop lists them, the one shown checked.
    @ViewBuilder
    private var threadMenu: some View {
        Section {
            Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
        }
        // Toggles, not a picker: a menu's picker drops each option's subtitle, which says the thread's state.
        Section {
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
        if model.hasMoreThreads {
            Section {
                Text("Older threads are on the desktop.")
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
