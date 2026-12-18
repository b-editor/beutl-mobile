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
    @ObservationIgnored private var templateLoadTask: Task<Void, Never>?
    /// Why templates could not be listed, until dismissed or loaded again.
    var templateError: String?
    private(set) var isCreatingProject = false
    /// Why the last project creation failed, until dismissed or retried.
    var createError: String?
    /// The creation request ended without a confirmed result, so retrying could create a second project.
    private(set) var createOutcomeUnknown = false
    /// Projects returned by creation, kept until a later list confirms them or a removal arrives.
    @ObservationIgnored private var pendingCreated: [String: RemoteProject] = [:]
    /// The account's hosted repositories that are not cloned on the host yet.
    private(set) var hostedRepositories: [RemoteHostedRepository] = []
    private(set) var isLoadingHosted = false
    /// The hosted repository being cloned and opened on the host now.
    private(set) var openingHostedId: String?
    /// Why the last hosted repository request failed, until it succeeds or is retried.
    var hostedError: String?
    /// The hosted open ended without a confirmed result, so retrying could clone again without reconciling.
    private(set) var hostedOutcomeUnknown = false

    init(source: any ProjectListSource) {
        self.source = source
        self.thumbnails = ThumbnailCache(source: source)
    }

    /// Lists the projects and applies `projects/changed` until the task is cancelled.
    func run() async {
        let changes = await source.changes()
        await listProjects()
        // Consume project notifications while the optional hosted list loads, so a slow hosted request does not
        // hold back ordinary project updates.
        async let hosted: Void = refreshHostedRepositories()
        for await change in changes {
            apply(change)
        }
        await hosted
    }

    /// Lists the projects again.
    func refresh() async {
        await listProjects()
        await refreshHostedRepositories()
    }

    private func listProjects() async {
        do {
            let list = try await source.listProjects()
            var byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let listedIds = Set(list.map(\.id))
            for id in pendingCreated.keys.filter(listedIds.contains) {
                pendingCreated[id] = nil
            }
            for (id, project) in pendingCreated where !listedIds.contains(id) {
                // A cached list can predate a creation this session confirmed; keep it until a later
                // authoritative list includes it or a removal notification says it is gone.
                byId[id] = project
            }
            projects = byId
            let pendingIds = pendingCreated.keys.filter { byId[$0] != nil }
            order = pendingIds + list.map(\.id).filter { byId[$0] != nil && !pendingCreated.keys.contains($0) }
            loadState = .loaded
        } catch is CancellationError {
            return
        } catch {
            if projects.isEmpty {
                loadState = .failed(error.localizedDescription)
            }
        }
    }

    private func refreshHostedRepositories() async {
        guard !isLoadingHosted else { return }
        isLoadingHosted = true
        defer { isLoadingHosted = false }
        do {
            hostedRepositories = try await source.hostedRepositories()
            hostedError = nil
            hostedOutcomeUnknown = false
        } catch is CancellationError {
        } catch is RemoteProjectsUnsupportedError {
            hostedRepositories = []
            hostedError = nil
            hostedOutcomeUnknown = false
        } catch is RemoteHostOfflineError {
        } catch {
            hostedError = (error as? RemoteRPCError)?.message ?? error.localizedDescription
        }
    }

    /// Clones the hosted repository on the host, opens its project and stores it for navigation.
    func openHostedRepository(_ repository: RemoteHostedRepository) async -> RemoteProject? {
        guard openingHostedId == nil else { return nil }
        openingHostedId = repository.id
        hostedError = nil
        hostedOutcomeUnknown = false
        defer { openingHostedId = nil }
        do {
            let opened = try await source.openHostedRepository(id: repository.id)
            hostedRepositories.removeAll { $0.id == repository.id }
            storeCreatedProject(opened.project)
            Task { await refresh() }
            return opened.project
        } catch is CancellationError {
            return nil
        } catch {
            if error is RemoteRequestTimeoutError || error is RemoteSessionClosedError {
                hostedOutcomeUnknown = true
                hostedError = String(localized: "The desktop may have cloned the repository, but didn’t confirm it. Refresh the project list before trying again.")
            } else {
                hostedError = (error as? RemoteRPCError)?.message ?? error.localizedDescription
            }
            return nil
        }
    }

    /// Merges a `projects/changed` notification into the list without listing again.
    func apply(_ change: RemoteProjectsChanged) {
        for id in change.removed {
            projects[id] = nil
            pendingCreated[id] = nil
            thumbnails.remove(id)
        }
        for id in change.changed.map(\.id) {
            pendingCreated[id] = nil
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
        if let templateLoadTask {
            await templateLoadTask.value
            return
        }
        isLoadingTemplates = true
        templateError = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isLoadingTemplates = false
                self.templateLoadTask = nil
            }
            do {
                self.templates = try await self.source.templates()
            } catch is CancellationError {
            } catch {
                self.templateError = error.localizedDescription
            }
        }
        templateLoadTask = task
        await task.value
    }

    /// Creates a project from a template on the host, stores the returned project for navigation, and refreshes the
    /// list in the background.
    func createProject(templateId: String, name: String?) async -> RemoteProject? {
        guard !isCreatingProject else { return nil }
        isCreatingProject = true
        createError = nil
        createOutcomeUnknown = false
        defer { isCreatingProject = false }
        do {
            let project = try await source.createProject(templateId: templateId, name: name)
            storeCreatedProject(project)
            Task { await refresh() }
            return project
        } catch is CancellationError {
            return nil
        } catch {
            if error is RemoteRequestTimeoutError || error is RemoteSessionClosedError {
                createOutcomeUnknown = true
                createError = String(localized: "The desktop may have created the project, but didn’t confirm it. Refresh the project list before trying again.")
            } else {
                createError = (error as? RemoteRPCError)?.message ?? error.localizedDescription
            }
            return nil
        }
    }

    // The creation response is authoritative for navigation: keep the project even when a later list fails or is
    // stale, and let the background refresh reconcile the rest of the list.
    private func storeCreatedProject(_ project: RemoteProject) {
        pendingCreated[project.id] = project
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
