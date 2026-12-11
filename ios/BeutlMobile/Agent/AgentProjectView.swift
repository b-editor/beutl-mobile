import SwiftUI

/// A project's agent screen: its threads over the project's picture. On a phone a thread opens on its own screen; on
/// an iPad the thread list and the thread sit side by side.
struct AgentProjectView: View {
    let project: RemoteProject
    @State private var model: AgentProjectModel
    /// Not state: the list hands over a new source when the project's thumbnail version changes.
    private let backdrop: any AgentBackdropSource
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(project: RemoteProject, source: any AgentSource, backdrop: any AgentBackdropSource) {
        self.project = project
        _model = State(initialValue: AgentProjectModel(projectId: project.id, source: source))
        self.backdrop = backdrop
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                HStack(spacing: 0) {
                    threadList
                        .frame(width: 340)
                    Rectangle()
                        .fill(BeutlTheme.stroke)
                        .frame(width: 1)
                        .ignoresSafeArea()
                    selectedThread
                        .frame(maxWidth: .infinity)
                }
                .onChange(of: model.threads.map(\.id), initial: true) { _, ids in
                    // The iPad always shows a thread when there is one, unless a new one is being started.
                    if model.selectedThreadId == nil, model.newThread == nil { model.selectedThreadId = ids.first }
                }
                .onChange(of: model.selectedThreadId) { _, id in
                    if id != nil, model.newThread != nil { model.endNewThread(selecting: nil) }
                }
            } else {
                threadList
            }
        }
        .background { AgentBackdropView(source: backdrop) }
        .navigationTitle(project.name)
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { newThreadButton }
        }
        .navigationDestination(for: AgentThreadRoute.self) { route in
            AgentThreadScreen(project: model, threadId: route.threadId, backdrop: backdrop)
                // Opened straight onto a thread (state restoration), the list under it has not loaded the project.
                .task { await model.openIfNeeded() }
        }
        .navigationDestination(for: AgentNewThreadRoute.self) { _ in
            AgentNewThreadScreen(project: model, backdrop: backdrop)
                .task { await model.openIfNeeded() }
        }
        .task { await model.run() }
    }

    /// Starts a thread: on a phone on its own screen, on an iPad beside the list.
    @ViewBuilder
    private var newThreadButton: some View {
        if sizeClass == .regular {
            Button("New Thread", systemImage: "square.and.pencil") { model.beginNewThread() }
        } else {
            NavigationLink(value: AgentNewThreadRoute()) {
                Label("New Thread", systemImage: "square.and.pencil")
            }
        }
    }

    private var subtitle: String {
        guard model.loadState == .loaded else { return "" }
        let count = model.threads.count
        return count == 1 ? String(localized: "1 thread") : String(localized: "\(count) threads")
    }

    @ViewBuilder
    private var threadList: some View {
        switch model.loadState {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            if model.threads.isEmpty {
                ContentUnavailableView {
                    Label("No Threads", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("Start a thread to ask the agent to edit this project.")
                } actions: {
                    if sizeClass == .regular {
                        Button("New Thread") { model.beginNewThread() }
                            .buttonStyle(.glassProminent)
                    } else {
                        NavigationLink("New Thread", value: AgentNewThreadRoute())
                            .buttonStyle(.glassProminent)
                    }
                }
            } else {
                List(selection: sizeClass == .regular ? $model.selectedThreadId : nil) {
                    ForEach(model.threads, id: \.id) { thread in
                        threadLink(AgentThreadRow(thread: thread))
                            .listRowInsets(sizeClass == .regular
                                ? EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
                                : EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                            .listRowBackground(rowBackground(thread.id))
                            .listRowSeparatorTint(AgentPalette.borderSubtle)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    }
                    if model.hasMoreThreads {
                        Text("Older threads are on the desktop.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .animation(.snappy, value: model.threads)
                .refreshable { await model.refreshThreads() }
            }
        }
    }

    @ViewBuilder
    private func threadLink(_ row: AgentThreadRow) -> some View {
        if sizeClass == .regular {
            AgentThreadRowView(row: row)
                .tag(row.id)
        } else {
            NavigationLink(value: AgentThreadRoute(threadId: row.id)) {
                AgentThreadRowView(row: row)
            }
        }
    }

    @ViewBuilder
    private func rowBackground(_ id: String) -> some View {
        if sizeClass == .regular, model.selectedThreadId == id {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BeutlTheme.accent.opacity(0.22))
                .padding(.horizontal, 8)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var selectedThread: some View {
        if let draft = model.newThread {
            AgentNewThreadView(model: draft, project: model) { model.endNewThread(selecting: $0) }
        } else if let id = model.selectedThreadId {
            AgentThreadView(model: model.threadModel(for: id), threadModelName: model.thread(id)?.model)
                .id(id)
        } else if model.loadState == .loaded {
            ContentUnavailableView("No Thread Selected", systemImage: "bubble.left.and.bubble.right")
        } else {
            Color.clear
        }
    }
}

/// A thread on the list: its title with the time or status at the right, then the provider and model, as T3 Code's
/// thread list lays out a row (MIT, see THIRD_PARTY_NOTICES.md).
struct AgentThreadRowView: View {
    let row: AgentThreadRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if row.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(AgentPalette.subtle)
                        .accessibilityLabel("Pinned")
                }
                Text(row.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                status
            }
            Text(row.providerLine)
                .font(.footnote)
                .foregroundStyle(AgentPalette.muted)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        switch row.badge {
        case .needsApproval:
            chip("Approval", symbol: "exclamationmark.shield", color: BeutlTheme.attention)
        case .working:
            chip("Working", symbol: "circle.dashed", color: BeutlTheme.accent)
        case .idle:
            if row.isUnread {
                chip("Done", symbol: "checkmark.circle", color: BeutlTheme.online)
            } else if let date = row.lastActivity {
                Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    .font(.footnote)
                    .foregroundStyle(AgentPalette.muted)
                    .lineLimit(1)
            }
        }
    }

    private func chip(_ title: LocalizedStringKey, symbol: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(title).font(.footnote.weight(.bold))
        }
        .foregroundStyle(color)
        .fixedSize()
    }
}
