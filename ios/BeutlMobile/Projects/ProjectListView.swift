import SwiftUI

/// The first screen: the projects on the paired desktop.
///
/// Projects whose agent is working or waiting for approval come first, then the recent ones. On a phone a project
/// opens on its own screen; on an iPad the projects are the sidebar and the chosen project's thread is beside them.
struct ProjectListView: View {
    @State private var model: ProjectListModel
    @State private var path = NavigationPath()
    /// The project beside the sidebar on an iPad.
    @State private var selected: ProjectRoute?
    @Environment(\.horizontalSizeClass) private var sizeClass
    private let agent: any AgentSource

    init(source: any ProjectListSource, agent: any AgentSource = EmptyAgentSource()) {
        _model = State(initialValue: ProjectListModel(source: source))
        self.agent = agent
        if let route = FakeData.openRoute {
            let project = ProjectRoute(id: route.project, threadId: route.thread)
            var path = NavigationPath()
            path.append(project)
            _path = State(initialValue: path)
            _selected = State(initialValue: project)
        }
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                NavigationSplitView {
                    projects
                        .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 440)
                } detail: {
                    NavigationStack {
                        if let selected {
                            projectScreen(selected)
                                .id(selected.id)
                        } else {
                            ContentUnavailableView(
                                "No Project Selected", systemImage: "film.stack",
                                description: Text("Choose a project to talk to its agent."))
                        }
                    }
                }
            } else {
                NavigationStack(path: $path) {
                    projects
                        .navigationDestination(for: ProjectRoute.self) { projectScreen($0) }
                }
            }
        }
        .task { await model.run() }
    }

    /// The project list with its title, desktop and search.
    private var projects: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BeutlTheme.background)
            .navigationTitle("Projects")
            // The desktop this list comes from, switching to another one, and why its
            // projects cannot be shown (#4).
            .safeAreaInset(edge: .top) { HostStatusBanner() }
            .toolbar { ToolbarItem(placement: .topBarLeading) { HostPicker() } }
            .searchable(text: $model.searchText, prompt: "Search projects")
    }

    @ViewBuilder
    private func projectScreen(_ route: ProjectRoute) -> some View {
        if let project = model.projects[route.id] {
            AgentProjectView(
                project: project, source: agent,
                backdrop: ThumbnailBackdropSource(
                    thumbnails: model.thumbnails, projectId: project.id,
                    version: project.thumbnailVersion),
                threadId: route.threadId)
        } else if model.loadState == .loading {
            ProgressView()
        } else {
            ContentUnavailableView(
                "Project Not Available", systemImage: "questionmark.folder",
                description: Text("The desktop no longer lists this project."))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            ProgressView()
                .controlSize(.large)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can't Load Projects", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await model.refresh() }
                }
                .buttonStyle(.glassProminent)
            }
        case .loaded:
            list
        }
    }

    private var list: some View {
        let sections = model.sections
        return ScrollView {
            if sections.isEmpty {
                Group {
                    if model.searchText.isEmpty {
                        ContentUnavailableView(
                            "No Projects",
                            systemImage: "film.stack",
                            description: Text("Projects you open in Beutl on the desktop appear here."))
                    } else {
                        ContentUnavailableView.search(text: model.searchText)
                    }
                }
                .padding(.top, 80)
            }
            LazyVGrid(
                // One column in the iPad's sidebar, as many as fit on a phone turned sideways.
                columns: sizeClass == .regular
                    ? [GridItem(.flexible(), alignment: .top)]
                    : [GridItem(.adaptive(minimum: 360), spacing: 14, alignment: .top)],
                alignment: .leading,
                spacing: 12
            ) {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            rowLink(row)
                        }
                    } header: {
                        SectionHeader(section: section)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .animation(.snappy, value: sections)
        }
        .refreshable { await model.refresh() }
    }

    @ViewBuilder
    private func rowLink(_ row: ProjectRow) -> some View {
        if row.isMissing {
            ProjectRowView(row: row, thumbnails: model.thumbnails)
        } else if sizeClass == .regular {
            Button {
                selected = ProjectRoute(id: row.id)
            } label: {
                ProjectRowView(row: row, thumbnails: model.thumbnails)
                    .overlay {
                        if selected?.id == row.id {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(BeutlTheme.accent, lineWidth: 2)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected?.id == row.id ? .isSelected : [])
        } else {
            NavigationLink(value: ProjectRoute(id: row.id)) {
                ProjectRowView(row: row, thumbnails: model.thumbnails)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Opens a project's agent screen, on a thread when one is named (state restoration), else on the latest one.
struct ProjectRoute: Hashable {
    let id: String
    var threadId: String?
}

private struct SectionHeader: View {
    let section: ProjectSection

    var body: some View {
        HStack(spacing: 6) {
            Text(section.title)
            Text("\(section.rows.count)")
                .foregroundStyle(BeutlTheme.textTertiary)
            Spacer()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(BeutlTheme.textSecondary)
        .padding(.top, 14)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }
}

#Preview {
    let (account, hosts) = FakeData.make()
    ProjectListView(source: FakeProjectListSource.sample(), agent: FakeAgentSource.sample())
        .environment(account)
        .environment(hosts)
        .preferredColorScheme(.dark)
}
