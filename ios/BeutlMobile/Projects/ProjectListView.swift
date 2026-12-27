import SwiftUI

/// The first screen: the projects on the chosen desktop.
///
/// Projects whose agent is working or waiting for approval come first, as large tiles led by their picture; the
/// others follow as a grid of thumbnails, then the account's hosted repositories that are not on the desktop yet. On
/// a phone a project opens on its own screen; on an iPad the projects are the sidebar and the chosen project is
/// beside them.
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
                id: route.project, threadId: route.thread, opensPreview: tab.preview,
                startsFullScreen: tab.fullScreen)])
        }
    }

    private var isOffline: Bool { directory.selectedHost?.isOnline == false }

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
                            EmptyStateView(
                                symbol: "film.stack", title: String(localized: "No Project Selected"),
                                message: String(localized: "Choose a project to talk to its agent and watch it live."))
                                .background(BeutlTheme.background)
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
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { HostPicker() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Project", systemImage: "plus") { showingNewProject = true }
                        .disabled(isOffline)
                }
            }
            .searchable(text: $model.searchText, prompt: "Search projects")
            .sheet(isPresented: $showingNewProject) {
                NewProjectSheet(model: model, isOffline: isOffline) { project in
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
                threadId: route.threadId, previewSource: preview, opensPreview: route.opensPreview,
                startsFullScreen: route.startsFullScreen, isReadOnly: isOffline)
        } else if model.loadState == .loading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BeutlTheme.background)
        } else {
            EmptyStateView(
                symbol: "questionmark.folder", title: String(localized: "Project Not Available"),
                message: String(localized: "The desktop no longer lists this project."))
                .background(BeutlTheme.background)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    DemoBanner()
                    HostStatusBanner()
                    ProjectListPlaceholder(columns: columns)
                }
                .padding(.horizontal, margin)
            }
            .scrollDisabled(true)
        case .failed(let message):
            // The banner stays: it often says why, such as the desktop waiting to approve this phone.
            VStack(spacing: 0) {
                HostStatusBanner()
                    .padding(.horizontal, margin)
                    .padding(.top, 4)
                EmptyStateView(
                    symbol: "exclamationmark.triangle", title: String(localized: "Can't Load Projects"),
                    message: message, tint: BeutlTheme.attention
                ) {
                    Button("Try Again") {
                        Task { await model.refresh() }
                    }
                    .buttonStyle(.beutl())
                }
            }
        case .loaded:
            list
        }
    }

    private var margin: CGFloat { BeutlTheme.margin(sizeClass) }

    /// Two columns on a phone held upright and in the iPad's sidebar, more as the width allows.
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 14, alignment: .top)]
    }

    private var list: some View {
        let sections = model.sections
        let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosted = query.isEmpty
            ? model.hostedRepositories
            : model.hostedRepositories.filter { $0.name.localizedStandardContains(query) }
        let hasHosted = !hosted.isEmpty || model.hostedError != nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                DemoBanner()
                HostStatusBanner()
                if sections.isEmpty && !hasHosted {
                    Group {
                        if model.searchText.isEmpty {
                            EmptyStateView(
                                symbol: "film.stack", title: String(localized: "No Projects"),
                                message: String(localized: "Projects you open in Beutl on the desktop appear here."))
                        } else {
                            ContentUnavailableView.search(text: model.searchText)
                        }
                    }
                    .padding(.top, 60)
                }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeader(title: section.title, count: section.rows.count)
                        switch section.kind {
                        case .active:
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 320), spacing: 14, alignment: .top)],
                                alignment: .leading, spacing: 14
                            ) {
                                ForEach(section.rows) { row in
                                    link(row) {
                                        ActiveProjectTile(
                                            row: row, thumbnails: model.thumbnails, isSelected: isSelected(row))
                                    }
                                }
                            }
                        case .recent:
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                                ForEach(section.rows) { row in
                                    link(row) {
                                        ProjectGridCard(
                                            row: row, thumbnails: model.thumbnails, isSelected: isSelected(row))
                                    }
                                }
                            }
                        }
                    }
                }
                if hasHosted {
                    hostedSection(hosted)
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, 4)
            .padding(.bottom, 32)
            .animation(.snappy, value: sections)
        }
        .scrollIndicators(.hidden)
        .refreshable { await model.refresh() }
    }

    private func hostedSection(_ hosted: [RemoteHostedRepository]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: String(localized: "On Beutl Web"), count: hosted.count)
            Text("Hosted repositories that aren't on this desktop yet.")
                .font(.footnote)
                .foregroundStyle(BeutlTheme.textSecondary)
                .padding(.top, -8)
            if let error = model.hostedError {
                VStack(alignment: .leading, spacing: 12) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(BeutlTheme.danger)
                    Button(model.hostedOutcomeUnknown ? "Refresh Projects" : "Try Again") {
                        Task { await model.refresh() }
                    }
                    .buttonStyle(.beutl(.secondary, size: .compact))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .beutlCard(radius: BeutlTheme.Radius.medium)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(hosted, id: \.id) { repository in
                    Button {
                        Task {
                            if let project = await model.openHostedRepository(repository) {
                                path = [ProjectRoute(id: project.id)]
                            }
                        }
                    } label: {
                        HostedRepositoryCard(
                            repository: repository, isOpening: model.openingHostedId == repository.id)
                    }
                    .buttonStyle(CardButtonStyle())
                    .disabled(model.openingHostedId != nil || model.hostedOutcomeUnknown)
                }
            }
        }
    }

    private func isSelected(_ row: ProjectRow) -> Bool {
        sizeClass == .regular && selected?.id == row.id
    }

    /// Opens the project: pushed on a phone, beside the sidebar on an iPad. A missing project does not open.
    @ViewBuilder
    private func link<Label: View>(_ row: ProjectRow, @ViewBuilder label: () -> Label) -> some View {
        if row.isMissing {
            label()
        } else if sizeClass == .regular {
            Button {
                path = [ProjectRoute(id: row.id)]
            } label: {
                label()
            }
            .buttonStyle(CardButtonStyle())
        } else {
            NavigationLink(value: ProjectRoute(id: row.id)) {
                label()
            }
            .buttonStyle(CardButtonStyle())
        }
    }
}

/// Opens a project's screen, on a thread when one is named (state restoration), else on the latest one.
struct ProjectRoute: Hashable {
    let id: String
    var threadId: String?
    /// Opens with the preview expanded, and in full screen (fake data at launch, for screenshots).
    var opensPreview = false
    var startsFullScreen = false
}

/// The list's shape while the projects load: a tile and a grid of blank cards.
private struct ProjectListPlaceholder: View {
    let columns: [GridItem]
    @State private var isDim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 6).frame(width: 140, height: 20)
            RoundedRectangle(cornerRadius: BeutlTheme.Radius.large + 2, style: .continuous)
                .aspectRatio(16 / 9, contentMode: .fit)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        RoundedRectangle(cornerRadius: BeutlTheme.Radius.medium, style: .continuous)
                            .aspectRatio(16 / 9, contentMode: .fit)
                        RoundedRectangle(cornerRadius: 4).frame(width: 110, height: 12)
                        RoundedRectangle(cornerRadius: 4).frame(width: 70, height: 10)
                    }
                }
            }
            .padding(.top, 16)
        }
        .foregroundStyle(BeutlTheme.surface)
        .opacity(isDim ? 0.55 : 1)
        // Breathes while loading, and stands still with Reduce Motion, also when it is turned on meanwhile.
        .onChange(of: reduceMotion, initial: true) { _, reduced in
            if reduced {
                withAnimation(.default) { isDim = false }
            } else {
                withAnimation(.easeInOut(duration: 0.9).repeatForever()) { isDim = true }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading projects")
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
