import SwiftUI

/// The first screen: the projects on the paired desktop.
///
/// Projects whose agent is working or waiting for approval come first, then the recent ones. On a phone a project
/// opens on its own screen; on an iPad the projects are the sidebar and the chosen project's thread is beside them.
struct ProjectListView: View {
    @State private var model: ProjectListModel
    /// The open project: pushed on a phone, beside the sidebar on an iPad. One state for both, so the project stays
    /// open when the window changes width.
    @State private var path: [ProjectRoute] = []
    @State private var showingNewProject = false
    private var selected: ProjectRoute? { path.last }
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(HostDirectory.self) private var directory
    private let agent: any AgentSource
    private let preview: any PreviewSource

    init(
        source: any ProjectListSource, agent: any AgentSource = EmptyAgentSource(),
        preview: any PreviewSource = EmptyPreviewSource()
    ) {
        _model = State(initialValue: ProjectListModel(source: source))
        self.agent = agent
        self.preview = preview
        if let route = FakeData.openRoute {
            let tab = FakeData.openTab
            _path = State(initialValue: [ProjectRoute(
                id: route.project, threadId: route.thread, mode: tab.mode, startsFullScreen: tab.fullScreen,
                frozenProgress: FakeData.frozenProgress)])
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
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { HostPicker() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Project", systemImage: "plus") { showingNewProject = true }
                        .disabled(directory.selectedHost?.isOnline == false)
                        .accessibilityLabel("New Project")
                }
            }
            .searchable(text: $model.searchText, prompt: "Search projects")
            .sheet(isPresented: $showingNewProject) {
                NewProjectSheet(model: model, isOffline: directory.selectedHost?.isOnline == false) { project in
                    showingNewProject = false
                    path = [ProjectRoute(id: project.id)]
                }
            }
    }

    @ViewBuilder
    private func projectScreen(_ route: ProjectRoute) -> some View {
        if let project = model.projects[route.id] {
            AgentProjectView(
                project: project, source: agent,
                backdrop: ThumbnailBackdropSource(
                    thumbnails: model.thumbnails, projectId: project.id,
                    version: project.thumbnailVersion),
                threadId: route.threadId, previewSource: preview, mode: route.mode,
                startsFullScreen: route.startsFullScreen, frozenProgress: route.frozenProgress,
                isReadOnly: directory.selectedHost?.isOnline == false)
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
        let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosted = query.isEmpty
            ? model.hostedRepositories
            : model.hostedRepositories.filter { $0.name.localizedStandardContains(query) }
        let hasHosted = !hosted.isEmpty || model.hostedError != nil
        return ScrollView {
            if sections.isEmpty && !hasHosted {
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
                if hasHosted {
                    Section {
                        ForEach(hosted, id: \.id) { repository in
                            hostedRow(repository)
                        }
                        if let error = model.hostedError {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(BeutlTheme.missing)
                                Button(model.hostedOutcomeUnknown ? "Refresh Projects" : "Try Again") {
                                    Task { await model.refresh() }
                                }
                                .buttonStyle(.glassProminent)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(BeutlTheme.surface, in: .rect(cornerRadius: 16))
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text("Hosted Repositories")
                            Text("\(hosted.count)")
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
                path = [ProjectRoute(id: row.id)]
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

    @ViewBuilder
    private func hostedRow(_ repository: RemoteHostedRepository) -> some View {
        Button {
            Task {
                if let project = await model.openHostedRepository(repository) {
                    path = [ProjectRoute(id: project.id)]
                }
            }
        } label: {
            HostedRepositoryRowView(
                repository: repository, isOpening: model.openingHostedId == repository.id)
        }
        .buttonStyle(.plain)
        .disabled(model.openingHostedId != nil || model.hostedOutcomeUnknown)
    }
}

/// Opens a project's agent screen, on a thread when one is named (state restoration), else on the latest one.
struct ProjectRoute: Hashable {
    let id: String
    var threadId: String?
    /// The tab to open on, and whether the preview starts in full screen (fake data at launch).
    var mode: ProjectMode = .agent
    var startsFullScreen = false
    /// Holds the agent ⇄ preview transition at this progress (fake data at launch, for screenshots).
    var frozenProgress: Double?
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
    ProjectListView(
        source: FakeProjectListSource.sample(), agent: FakeAgentSource.sample(), preview: FakePreviewSource.sample())
        .environment(account)
        .environment(hosts)
        .preferredColorScheme(.dark)
}
