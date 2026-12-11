import SwiftUI

/// A project's agent screen: one of its threads over the project's picture. The navigation bar shows the thread's
/// title; tapping it opens a menu of the project's threads and "New Thread", which switches the thread in place.
struct AgentProjectView: View {
    let project: RemoteProject
    @State private var model: AgentProjectModel
    /// Not state: the list hands over a new source when the project's thumbnail version changes.
    private let backdrop: any AgentBackdropSource

    init(project: RemoteProject, source: any AgentSource, backdrop: any AgentBackdropSource, threadId: String? = nil) {
        self.project = project
        _model = State(initialValue: AgentProjectModel(projectId: project.id, source: source, threadId: threadId))
        self.backdrop = backdrop
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { AgentBackdropView(source: backdrop) }
            .navigationTitle(title)
            .navigationSubtitle(model.selection == nil ? "" : project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                if model.loadState == .loaded { threadMenu }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
                        .disabled(model.loadState != .loaded || model.selection == .newThread)
                }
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
        case .loaded:
            switch model.selection {
            case .thread(let id):
                AgentThreadView(model: model.threadModel(for: id), threadModelName: model.thread(id)?.model)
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
        switch model.selection {
        case .thread(let id): model.thread(id).map { AgentThreadRow(thread: $0).title } ?? String(localized: "New Thread")
        case .newThread: String(localized: "New Thread")
        case nil: project.name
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
