import Foundation
import Observation

/// A group of rows on the project list.
struct ProjectSection: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Projects whose agent is working or waiting for approval.
        case active
        /// The other recent projects, most recently edited first.
        case recent
    }

    let kind: Kind
    let rows: [ProjectRow]

    var id: Kind { kind }

    var title: String {
        switch kind {
        case .active: "Agents at Work"
        case .recent: "Recent"
        }
    }
}

/// The state behind the project list screen.
@MainActor
@Observable
final class ProjectListModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    private let source: any ProjectListSource
    let thumbnails: ThumbnailCache

    private(set) var loadState: LoadState = .loading
    /// The projects by ID.
    private(set) var projects: [String: RemoteProject] = [:]
    /// The host's order, most recent first.
    private(set) var order: [String] = []
    /// Filters the list by name.
    var searchText = ""
    /// The templates the new-project sheet offers.
    private(set) var templates: [RemoteProjectTemplate] = []
    private(set) var isLoadingTemplates = false
    /// Why templates could not be listed, until dismissed or loaded again.
    var templateError: String?
    private(set) var isCreatingProject = false
    /// Why the last project creation failed, until dismissed or retried.
    var createError: String?

    init(source: any ProjectListSource) {
        self.source = source
        self.thumbnails = ThumbnailCache(source: source)
    }

    /// Lists the projects and applies `projects/changed` until the task is cancelled.
    func run() async {
        let changes = await source.changes()
        await refresh()
        for await change in changes {
            apply(change)
        }
    }

    /// Lists the projects again.
    func refresh() async {
        do {
            let list = try await source.listProjects()
            projects = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            order = list.map(\.id)
            loadState = .loaded
        } catch is CancellationError {
            return
        } catch {
            if projects.isEmpty {
                loadState = .failed(error.localizedDescription)
            }
        }
    }

    /// Merges a `projects/changed` notification into the list without listing again.
    func apply(_ change: RemoteProjectsChanged) {
        for id in change.removed {
            projects[id] = nil
            thumbnails.remove(id)
        }
        for project in change.changed {
            projects[project.id] = project
        }
        var seen = Set<String>()
        var newOrder = change.order.filter { projects[$0] != nil && seen.insert($0).inserted }
        // Keep anything the order left out rather than drop it, after the rest.
        newOrder += order.filter { projects[$0] != nil && seen.insert($0).inserted }
        newOrder += change.changed.map(\.id).filter { seen.insert($0).inserted }
        order = newOrder
        // The host sends changes only after a list succeeded, such as the source's own list after the desktop
        // started a new session, so the list is current even if the first load failed.
        loadState = .loaded
    }

    /// Lists the project templates for the new-project sheet.
    func loadTemplates() async {
        guard !isLoadingTemplates else { return }
        isLoadingTemplates = true
        templateError = nil
        defer { isLoadingTemplates = false }
        do {
            templates = try await source.templates()
        } catch is CancellationError {
        } catch {
            templateError = error.localizedDescription
        }
    }

    /// Creates a project from a template on the host, stores the returned project for navigation, and refreshes the
    /// list in the background.
    func createProject(templateId: String, name: String?) async -> RemoteProject? {
        guard !isCreatingProject else { return nil }
        isCreatingProject = true
        createError = nil
        defer { isCreatingProject = false }
        do {
            let project = try await source.createProject(templateId: templateId, name: name)
            storeCreatedProject(project)
            Task { await refresh() }
            return project
        } catch is CancellationError {
            return nil
        } catch {
            createError = error.localizedDescription
            return nil
        }
    }

    // The creation response is authoritative for navigation: keep the project even when a later list fails or is
    // stale, and let the background refresh reconcile the rest of the list.
    private func storeCreatedProject(_ project: RemoteProject) {
        projects[project.id] = project
        order.removeAll { $0 == project.id }
        order.insert(project.id, at: 0)
        loadState = .loaded
    }

    /// The rows to show: active projects on top, then the recent ones, filtered by the search.
    var sections: [ProjectSection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = order.enumerated().compactMap { index, id -> (Int, ProjectRow)? in
            guard let project = projects[id] else { return nil }
            if !query.isEmpty, !project.name.localizedStandardContains(query) { return nil }
            return (index, ProjectRow(project: project))
        }
        let active = rows.filter { $0.1.isActive }.sorted { a, b in
            // Waiting for the user comes before working; then the most recent edit.
            let ra = a.1.badge == .needsApproval ? 0 : 1, rb = b.1.badge == .needsApproval ? 0 : 1
            if ra != rb { return ra < rb }
            return Self.byLastEdited(a, b)
        }
        let recent = rows.filter { !$0.1.isActive }.sorted(by: Self.byLastEdited)
        return [
            ProjectSection(kind: .active, rows: active.map(\.1)),
            ProjectSection(kind: .recent, rows: recent.map(\.1)),
        ].filter { !$0.rows.isEmpty }
    }

    /// Most recently edited first; projects without a time (missing ones) after those
    /// with one; ties keep the host's order.
    private static func byLastEdited(_ a: (Int, ProjectRow), _ b: (Int, ProjectRow)) -> Bool {
        switch (a.1.lastEdited, b.1.lastEdited) {
        case let (da?, db?) where da != db: da > db
        case (_?, nil): true
        case (nil, _?): false
        default: a.0 < b.0
        }
    }
}
