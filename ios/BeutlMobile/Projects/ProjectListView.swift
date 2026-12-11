import SwiftUI

/// The first screen: the projects on the paired desktop.
///
/// Projects whose agent is working or waiting for approval come first, then the
/// recent ones. One column on a phone, more on an iPad.
struct ProjectListView: View {
    @State private var model: ProjectListModel

    init(source: any ProjectListSource) {
        _model = State(initialValue: ProjectListModel(source: source))
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BeutlTheme.background)
                .navigationTitle("Projects")
                .toolbar {
                    // HOST PICKER (#4): the desktop this list comes from, and switching to
                    // another one, goes here. A fixed label until sign-in and hosts land.
                    ToolbarItem(placement: .topBarLeading) {
                        HostPickerPlaceholder()
                    }
                }
                .searchable(text: $model.searchText, prompt: "Search projects")
                .navigationDestination(for: ProjectRoute.self) { route in
                    if let project = model.projects[route.id] {
                        AgentPlaceholderView(project: project)
                    }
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
                columns: [GridItem(.adaptive(minimum: 360), spacing: 14, alignment: .top)],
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
        } else {
            NavigationLink(value: ProjectRoute(id: row.id)) {
                ProjectRowView(row: row, thumbnails: model.thumbnails)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Opens a project's agent screen.
struct ProjectRoute: Hashable {
    let id: String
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

/// Where #4's host picker goes: the current desktop, with a menu to switch.
private struct HostPickerPlaceholder: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "desktopcomputer")
            Text("Desktop")
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(BeutlTheme.textPrimary)
        .padding(.horizontal, 6)
        .fixedSize()
            .accessibilityHint("Switching desktops comes later.")
    }
}

#Preview {
    ProjectListView(source: FakeProjectListSource.sample())
        .preferredColorScheme(.dark)
}
