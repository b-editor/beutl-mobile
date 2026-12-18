import Foundation
import Testing
@testable import BeutlMobile

@MainActor
struct ProjectListModelTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func project(
        _ id: String,
        name: String? = nil,
        state: RemoteAgentState = .idle,
        editedMinutesAgo: Double? = 10,
        missing: Bool = false,
        open: Bool = false,
        threads: Int = 0,
        unread: Int = 0,
        thumbnail: String? = "v1"
    ) -> RemoteProject {
        RemoteProject(
            id: id, name: name ?? id, path: "/p/\(id).bep", isMissing: missing, threadCount: threads,
            unreadThreadCount: unread, agentState: state, isOpen: open,
            lastEditedAt: editedMinutesAgo.map { now.addingTimeInterval(-$0 * 60).formatted(.iso8601) },
            scene: missing ? nil : RemoteSceneSummary(width: 1920, height: 1080, frameRate: "30/1", duration: 83),
            thumbnailVersion: missing ? nil : thumbnail)
    }

    private func loadedModel(_ projects: [RemoteProject]) async -> (ProjectListModel, FakeProjectListSource) {
        let source = FakeProjectListSource(projects: projects)
        let model = ProjectListModel(source: source)
        await model.refresh()
        return (model, source)
    }

    private func ids(_ model: ProjectListModel) -> [ProjectSection.Kind: [String]] {
        Dictionary(uniqueKeysWithValues: model.sections.map { ($0.kind, $0.rows.map(\.id)) })
    }

    // MARK: Grouping and sorting

    @Test func groupsActiveAgentsOnTopAndSortsRecentsByLastEdited() async {
        let (model, _) = await loadedModel([
            Self.project("a", editedMinutesAgo: 30),
            Self.project("b", state: .working, editedMinutesAgo: 50),
            Self.project("c", editedMinutesAgo: 5),
            Self.project("d", state: .needsApproval, editedMinutesAgo: 90),
            Self.project("e", state: .working, editedMinutesAgo: 1),
        ])

        #expect(model.sections.map(\.kind) == [.active, .recent])
        // Waiting for approval first, then working by last edit.
        #expect(ids(model)[.active] == ["d", "e", "b"])
        #expect(ids(model)[.recent] == ["c", "a"])
    }

    @Test func leavesOutAnEmptyActiveSection() async {
        let (model, _) = await loadedModel([Self.project("a"), Self.project("b")])
        #expect(model.sections.map(\.kind) == [.recent])
    }

    @Test func listsMissingProjectsAfterTheDatedOnesInTheHostsOrder() async {
        let (model, _) = await loadedModel([
            Self.project("gone1", editedMinutesAgo: nil, missing: true),
            Self.project("a", editedMinutesAgo: 60),
            Self.project("gone2", editedMinutesAgo: nil, missing: true),
            Self.project("b", editedMinutesAgo: 5),
        ])

        #expect(ids(model)[.recent] == ["b", "a", "gone1", "gone2"])
        let missing = model.sections[0].rows.filter(\.isMissing).map(\.id)
        #expect(missing == ["gone1", "gone2"])
    }

    // MARK: Rows

    @Test func mapsAgentStatesToBadges() {
        #expect(ProjectRow(project: Self.project("a", state: .working)).badge == .working)
        #expect(ProjectRow(project: Self.project("a", state: .needsApproval)).badge == .needsApproval)
        #expect(ProjectRow(project: Self.project("a", state: .idle)).badge == .idle)
        #expect(ProjectRow(project: Self.project("a", state: .working)).isActive)
        #expect(!ProjectRow(project: Self.project("a", state: .idle)).isActive)
    }

    @Test func formatsTheSceneDetails() {
        var project = Self.project("a", open: true, threads: 3, unread: 1)
        project.scene = RemoteSceneSummary(width: 3840, height: 2160, frameRate: "30000/1001", duration: 3725.9)
        let row = ProjectRow(project: project)
        #expect(row.resolution == "3840×2160")
        #expect(row.frameRate == "29.97 fps")
        #expect(row.length == "1:02:05")
        #expect(row.isOpenOnDesktop)
        #expect(row.threadCount == 3)
        #expect(row.unreadThreadCount == 1)

        project.scene = RemoteSceneSummary(width: 1080, height: 1920, frameRate: "60/1", duration: 58)
        #expect(ProjectRow(project: project).frameRate == "60 fps")
        #expect(ProjectRow(project: project).length == "0:58")

        project.scene = RemoteSceneSummary(width: 1, height: 1, frameRate: "24000/1001", duration: 1)
        #expect(ProjectRow(project: project).frameRate == "23.98 fps")

        project.scene = RemoteSceneSummary(width: 1, height: 1, frameRate: "30/0", duration: 1)
        #expect(ProjectRow(project: project).frameRate == nil)
    }

    @Test func aMissingProjectHasNoDetails() {
        let row = ProjectRow(project: Self.project("a", editedMinutesAgo: nil, missing: true))
        #expect(row.isMissing)
        #expect(row.resolution == nil)
        #expect(row.frameRate == nil)
        #expect(row.length == nil)
        #expect(row.lastEdited == nil)
    }

    @Test func readsTimesAsDotNetWritesThem() throws {
        let seven = try #require(ProjectRow.parseDate("2026-12-11T09:30:00.1234567+00:00"))
        #expect(abs(seven.timeIntervalSince1970 - 1_796_981_400.1234567) < 0.0001)
        #expect(ProjectRow.parseDate("2026-12-11T18:30:00+09:00") == Date(timeIntervalSince1970: 1_796_981_400))
        #expect(ProjectRow.parseDate("2026-12-11T09:30:00Z") == Date(timeIntervalSince1970: 1_796_981_400))
        #expect(ProjectRow.parseDate("yesterday") == nil)
    }

    // MARK: Search

    @Test func searchesByNameIgnoringCaseAndAccents() async {
        let (model, _) = await loadedModel([
            Self.project("a", name: "Café Opening", state: .working),
            Self.project("b", name: "Kyoto Vlog"),
            Self.project("c", name: "Cafe menu"),
        ])

        model.searchText = "cafe"
        #expect(ids(model)[.active] == ["a"])
        #expect(ids(model)[.recent] == ["c"])

        model.searchText = "  vlog "
        #expect(model.sections.flatMap(\.rows).map(\.id) == ["b"])

        model.searchText = "nothing"
        #expect(model.sections.isEmpty)

        model.searchText = ""
        #expect(model.sections.flatMap(\.rows).count == 3)
    }

    // MARK: projects/changed

    @Test func appliesChangesWithoutListingAgain() async {
        let (model, source) = await loadedModel([
            Self.project("a", editedMinutesAgo: 5),
            Self.project("b", editedMinutesAgo: 10),
            Self.project("c", editedMinutesAgo: 15),
        ])

        model.apply(RemoteProjectsChanged(
            changed: [
                Self.project("b", state: .needsApproval, editedMinutesAgo: 10, threads: 1, unread: 1),
                Self.project("n", name: "New", editedMinutesAgo: 1),
            ],
            removed: ["c"],
            order: ["n", "a", "b"]))

        #expect(ids(model)[.active] == ["b"])
        #expect(ids(model)[.recent] == ["n", "a"])
        #expect(model.projects["c"] == nil)
        #expect(model.order == ["n", "a", "b"])
        #expect(model.projects["b"]?.unreadThreadCount == 1)
        #expect(await source.listCount == 1)
    }

    @Test func keepsProjectsAnOrderLeavesOut() async {
        let (model, _) = await loadedModel([Self.project("a"), Self.project("b")])
        model.apply(RemoteProjectsChanged(changed: [Self.project("n")], removed: [], order: ["b"]))
        #expect(model.order == ["b", "a", "n"])
    }

    @Test func runAppliesNotificationsFromTheSource() async throws {
        let source = FakeProjectListSource(projects: [Self.project("a"), Self.project("b")])
        let model = ProjectListModel(source: source)
        let task = Task { await model.run() }
        defer { task.cancel() }

        try await waitUntil { model.loadState == .loaded }
        await source.send(changed: [Self.project("b", state: .working)])
        try await waitUntil { model.projects["b"]?.agentState == .working }

        #expect(ids(model)[.active] == ["b"])
        #expect(await source.listCount == 1)
    }

    @Test func showsAnErrorOnlyWhenNothingIsListed() async {
        let source = FakeProjectListSource(projects: [Self.project("a")])
        await source.setListError(URLError(.notConnectedToInternet))
        let model = ProjectListModel(source: source)
        await model.refresh()
        guard case .failed = model.loadState else {
            Issue.record("Expected a failure, got \(model.loadState)")
            return
        }

        await source.setListError(nil)
        await model.refresh()
        #expect(model.loadState == .loaded)

        await source.setListError(URLError(.notConnectedToInternet))
        await model.refresh()
        #expect(model.loadState == .loaded)
        #expect(model.projects.count == 1)
    }

    @Test func aChangeAfterAFailedLoadShowsTheList() async {
        let source = FakeProjectListSource(projects: [])
        await source.setListError(URLError(.notConnectedToInternet))
        let model = ProjectListModel(source: source)
        await model.refresh()
        model.apply(RemoteProjectsChanged(changed: [], removed: [], order: []))
        #expect(model.loadState == .loaded)
    }

    // MARK: Templates and creation

    @Test func listsTemplatesAndCreatesAProjectFromOne() async throws {
        let source = FakeProjectListSource(projects: [Self.project("a")])
        let model = ProjectListModel(source: source)
        await model.refresh()

        await model.loadTemplates()

        #expect(model.templateError == nil)
        #expect(model.templates.map(\.id).contains("builtin:landscape-hd"))
        #expect(model.templates.map(\.id).contains("user:My Intro"))
        let created = try #require(await model.createProject(templateId: "builtin:portrait-short", name: "Phone Cut"))
        #expect(created.name == "Phone Cut")
        #expect(created.path.contains("Phone Cut"))
        #expect(model.projects[created.id] != nil)
        #expect(model.order.first == created.id)
        #expect(await source.templateRequests == 1)
        #expect(await source.createRequests == [
            RemoteProjectCreateParams(templateId: "builtin:portrait-short", name: "Phone Cut"),
        ])

        let unnamed = try #require(await model.createProject(templateId: "builtin:square", name: nil))
        #expect(unnamed.name == "Project1")
        #expect(await source.createRequests.last == RemoteProjectCreateParams(
            templateId: "builtin:square", name: nil))
    }

    @Test func templateAndCreationErrorsStayOnTheSheet() async {
        let source = FakeProjectListSource(projects: [])
        await source.setTemplateError(RemoteProjectsUnsupportedError())
        let model = ProjectListModel(source: source)

        await model.loadTemplates()
        #expect(model.templates.isEmpty)
        #expect(model.templateError != nil)

        await source.setCreateError(URLError(.notConnectedToInternet))
        #expect(await model.createProject(templateId: "builtin:square", name: "Cut") == nil)
        #expect(model.createError != nil)
        #expect(!model.isCreatingProject)
    }

    @Test func templateLoadingErrorsStayVisibleWithCachedTemplates() async {
        let source = FakeProjectListSource(projects: [])
        let model = ProjectListModel(source: source)
        await model.loadTemplates()
        #expect(!model.templates.isEmpty)

        await source.setTemplateError(URLError(.notConnectedToInternet))
        await model.loadTemplates()

        #expect(!model.templates.isEmpty)
        #expect(model.templateError != nil)
    }

    @Test func keepsTheCreatedProjectWhenListingFailsAfterCreation() async throws {
        let source = FakeProjectListSource(projects: [])
        let model = ProjectListModel(source: source)
        await model.refresh()
        await source.setListError(URLError(.notConnectedToInternet))

        let created = try #require(await model.createProject(templateId: "builtin:square", name: "Offline Cut"))

        #expect(model.projects[created.id] == created)
        #expect(model.order.first == created.id)
        #expect(model.loadState == .loaded)
    }

    @Test func waitsForAnInFlightTemplateLoadBeforeReturning() async {
        let source = FakeProjectListSource(projects: [])
        let model = ProjectListModel(source: source)
        await source.holdTemplates()
        let first = Task { await model.loadTemplates() }
        while !(await source.hasHeldTemplateRequests) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let second = Task { await model.loadTemplates() }
        await source.releaseTemplates()
        await first.value
        await second.value

        #expect(!model.templates.isEmpty)
        #expect(await source.templateRequests == 1)
    }

    @Test func keepsCreatedProjectAcrossStaleCachedList() async throws {
        let source = FakeProjectListSource(projects: [])
        let model = ProjectListModel(source: source)
        await model.refresh()
        await source.setListOverride([])
        let created = try #require(await model.createProject(templateId: "builtin:square", name: "Phone Cut"))

        await model.refresh()
        #expect(model.projects[created.id] == created)
        #expect(model.order.first == created.id)

        await source.setListOverride([created])
        await model.refresh()
        #expect(model.projects[created.id] == created)

        await source.setListOverride([])
        await model.refresh()
        #expect(model.projects[created.id] == nil)
    }

    @Test func marksTimeoutAsUnknownCreationOutcomeButNotARefusal() async {
        let source = FakeProjectListSource(projects: [])
        let model = ProjectListModel(source: source)
        await model.refresh()
        await source.setCreateError(RemoteRequestTimeoutError(method: RemoteProjectCreateMethods.create))

        #expect(await model.createProject(templateId: "builtin:square", name: "Cut") == nil)
        #expect(model.createOutcomeUnknown)
        #expect(model.createError != nil)

        await source.setCreateError(RemoteRPCError(code: -32602, message: "The template is not available."))
        #expect(await model.createProject(templateId: "builtin:square", name: "Cut") == nil)
        #expect(!model.createOutcomeUnknown)
        #expect(model.createError == "The template is not available.")
    }

    // MARK: Thumbnails

    @Test func cachesThumbnailsByVersionAndSize() async {
        let source = FakeProjectListSource(projects: [Self.project("a", thumbnail: "v1")])
        let cache = ThumbnailCache(source: source)

        await cache.load(id: "a", version: "v1", maxSize: 300)
        #expect(cache.image(for: "a") != nil)
        #expect(cache.entries["a"]?.version == "v1")

        // Same version, same or smaller size: no request.
        await cache.load(id: "a", version: "v1", maxSize: 300)
        await cache.load(id: "a", version: "v1", maxSize: 200)
        #expect(await source.thumbnailRequests.count == 1)

        // Larger: fetched again without a version, so the host sends a picture.
        await cache.load(id: "a", version: "v1", maxSize: 400)
        #expect(await source.thumbnailRequests.count == 2)
        #expect(await source.thumbnailRequests.last?.version == nil)
        #expect(cache.entries["a"]?.maxSize == 400)

        // Larger than the host has (480): fetched once, then the 480 picture covers it.
        await cache.load(id: "a", version: "v1", maxSize: 900)
        await cache.load(id: "a", version: "v1", maxSize: 1000)
        #expect(await source.thumbnailRequests.count == 3)

        // A new version: fetched again, passing the version held.
        await source.send(changed: [Self.project("a", thumbnail: "v2")])
        await cache.load(id: "a", version: "v2", maxSize: 300)
        #expect(await source.thumbnailRequests.count == 4)
        #expect(await source.thumbnailRequests.last?.version == "v1")
        #expect(cache.entries["a"]?.version == "v2")
    }

    @Test func doesNotAskForAProjectWithoutAThumbnail() async {
        let source = FakeProjectListSource(projects: [Self.project("a", thumbnail: nil)])
        let cache = ThumbnailCache(source: source)
        await cache.load(id: "a", version: nil, maxSize: 300)
        #expect(await source.thumbnailRequests.isEmpty)
        #expect(cache.image(for: "a") == nil)
    }

    @Test func forgetsTheThumbnailOfARemovedProject() async {
        let (model, _) = await loadedModel([Self.project("a"), Self.project("b")])
        await model.thumbnails.load(id: "a", version: "v1", maxSize: 100)
        #expect(model.thumbnails.image(for: "a") != nil)
        model.apply(RemoteProjectsChanged(changed: [], removed: ["a"], order: ["b"]))
        #expect(model.thumbnails.image(for: "a") == nil)
    }

    @Test func listsHostedRepositoriesAndClonesOneWhenOpened() async throws {
        let repository = RemoteHostedRepository(
            id: "11111111-1111-1111-1111-111111111111", name: "Cloud Cut",
            updatedAt: Date.now.formatted(.iso8601))
        let source = FakeProjectListSource(projects: [], hostedRepositories: [repository])
        let model = ProjectListModel(source: source)
        await model.refresh()

        #expect(model.hostedRepositories == [repository])
        #expect(await source.hostedRequests == 1)
        let project = try #require(await model.openHostedRepository(repository))
        #expect(await source.openHostedRequests == [repository.id])
        #expect(model.hostedRepositories.isEmpty)
        #expect(model.projects[project.id] == project)
        #expect(model.order.first == project.id)
    }

    @Test func hidesHostedRepositoriesWhenTheDesktopIsOlderButShowsFailures() async {
        let source = FakeProjectListSource(projects: [])
        await source.setHostedError(RemoteProjectsUnsupportedError())
        let model = ProjectListModel(source: source)
        await model.refresh()
        #expect(model.hostedRepositories.isEmpty)
        #expect(model.hostedError == nil)

        await source.setHostedError(RemoteRPCError(code: -32603, message: "The account is unavailable."))
        await model.refresh()
        #expect(model.hostedError == "The account is unavailable.")

        let repository = RemoteHostedRepository(
            id: "22222222-2222-2222-2222-222222222222", name: "Cloud Short",
            updatedAt: Date.now.formatted(.iso8601))
        let failing = FakeProjectListSource(projects: [], hostedRepositories: [repository])
        await failing.setOpenHostedError(RemoteRPCError(code: -32602, message: "No project in that repository."))
        let failingModel = ProjectListModel(source: failing)
        #expect(await failingModel.openHostedRepository(repository) == nil)
        #expect(failingModel.hostedError == "No project in that repository.")
        #expect(!failingModel.hostedOutcomeUnknown)

        await failing.setOpenHostedError(RemoteRequestTimeoutError(method: RemoteHostedRepositoryMethods.open))
        #expect(await failingModel.openHostedRepository(repository) == nil)
        #expect(failingModel.hostedOutcomeUnknown)
        #expect(failingModel.hostedError != nil)
        await failing.setOpenHostedError(nil)
        await failingModel.refresh()
        #expect(!failingModel.hostedOutcomeUnknown)
    }

    @Test func runAppliesProjectChangesWhileHostedListLoads() async throws {
        let source = FakeProjectListSource(projects: [Self.project("a")])
        let model = ProjectListModel(source: source)
        await source.holdHosted()
        let task = Task { await model.run() }
        defer {
            task.cancel()
            Task { await source.releaseHosted() }
        }
        try await waitUntil { model.loadState == .loaded }
        while !(await source.hasHeldHostedRequests) {
            try await Task.sleep(for: .milliseconds(10))
        }

        await source.send(removed: ["a"])
        try await waitUntil { model.projects["a"] == nil }
        #expect(model.hostedRepositories.isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
