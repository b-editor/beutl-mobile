import Foundation
import UIKit

/// A ``ProjectListSource`` with projects held in memory, for previews, tests and the
/// app until the remote control client lands.
actor FakeProjectListSource: ProjectListSource {
    private(set) var projects: [RemoteProject]
    private(set) var templates: [RemoteProjectTemplate]
    private(set) var hosted: [RemoteHostedRepository]
    /// The thumbnail version of each project the fake can draw a picture for.
    private var thumbnailHues: [String: Double]
    private var continuations: [UUID: AsyncStream<RemoteProjectsChanged>.Continuation] = [:]

    /// Runs before a project that was created or cloned is returned, so that the other sources know it too.
    private let projectAdded: (@Sendable (RemoteProject) async -> Void)?

    /// Every `projects/thumbnail` request, in order.
    private(set) var thumbnailRequests: [RemoteThumbnailParams] = []
    /// How many times `projects/list` was called.
    private(set) var listCount = 0
    /// When set, `projects/list` throws it.
    var listError: (any Error)?
    /// When set, `projects/templates` throws it.
    var templateError: (any Error)?
    /// When set, `projects/create` throws it.
    var createError: (any Error)?
    /// When set, `projects/hosted` throws it.
    var hostedError: (any Error)?
    /// When set, `projects/hosted/open` throws it.
    var openHostedError: (any Error)?
    /// When set, `projects/list` returns this stale list instead of ``projects``.
    private var listOverride: [RemoteProject]?
    private var isHoldingTemplates = false
    private var heldTemplateRequests: [CheckedContinuation<Void, Never>] = []
    var hasHeldTemplateRequests: Bool { !heldTemplateRequests.isEmpty }
    private var isHoldingHosted = false
    private var heldHostedRequests: [CheckedContinuation<Void, Never>] = []
    var hasHeldHostedRequests: Bool { !heldHostedRequests.isEmpty }
    /// How many times `projects/templates` was called.
    private(set) var templateRequests = 0
    /// Every `projects/create` request, in order.
    private(set) var createRequests: [RemoteProjectCreateParams] = []
    /// How many times `projects/hosted` was called.
    private(set) var hostedRequests = 0
    /// Every `projects/hosted/open` request, in order.
    private(set) var openHostedRequests: [String] = []
    private var createdProjects = 0

    init(
        projects: [RemoteProject], thumbnailHues: [String: Double] = [:],
        templates: [RemoteProjectTemplate] = FakeProjectListSource.sampleTemplates,
        hostedRepositories: [RemoteHostedRepository] = [],
        projectAdded: (@Sendable (RemoteProject) async -> Void)? = nil
    ) {
        self.projects = projects
        self.projectAdded = projectAdded
        self.templates = templates
        self.hosted = hostedRepositories
        self.thumbnailHues = thumbnailHues
    }

    func listProjects() async throws -> [RemoteProject] {
        listCount += 1
        if let listError { throw listError }
        if let listOverride { return listOverride }
        return projects
    }

    func thumbnail(id: String, maxSize: Int, version: String?) async throws -> RemoteThumbnail {
        thumbnailRequests.append(RemoteThumbnailParams(id: id, maxSize: maxSize, version: version))
        guard let project = projects.first(where: { $0.id == id }) else {
            throw FakeSourceError.unknownProject
        }
        guard let current = project.thumbnailVersion else { throw FakeSourceError.noThumbnail }
        // The host's own thumbnail is 480 x 270 and it never sends more.
        let width = min(maxSize, 480)
        let height = width * 9 / 16
        if version == current {
            return RemoteThumbnail(version: current, width: 0, height: 0)
        }
        let jpeg = Self.drawThumbnail(width: width, height: height, hue: thumbnailHues[id] ?? 0.6)
        return RemoteThumbnail(version: current, width: width, height: height, jpeg: jpeg.base64EncodedString())
    }

    func changes() async -> AsyncStream<RemoteProjectsChanged> {
        let (stream, continuation) = AsyncStream.makeStream(of: RemoteProjectsChanged.self)
        let key = UUID()
        continuations[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(key) }
        }
        return stream
    }

    func templates() async throws -> [RemoteProjectTemplate] {
        templateRequests += 1
        if isHoldingTemplates {
            await withCheckedContinuation { continuation in
                heldTemplateRequests.append(continuation)
            }
        }
        if let templateError { throw templateError }
        return templates
    }

    func createProject(templateId: String, name: String?) async throws -> RemoteProject {
        createRequests.append(RemoteProjectCreateParams(templateId: templateId, name: name))
        if let createError { throw createError }
        guard let template = templates.first(where: { $0.id == templateId }) else {
            throw FakeSourceError.unknownTemplate
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let projectName: String
        if trimmed.isEmpty {
            var number = 1
            while projects.contains(where: { $0.name == "Project\(number)" }) {
                number += 1
            }
            projectName = "Project\(number)"
        } else {
            var candidate = trimmed
            var suffix = 1
            while projects.contains(where: { $0.name == candidate }) {
                suffix += 1
                candidate = "\(trimmed)\(suffix)"
            }
            projectName = candidate
        }
        createdProjects += 1
        let id = "created-\(createdProjects)"
        let project = RemoteProject(
            id: id, name: projectName, path: "/Users/me/Beutl/\(projectName)/\(projectName).bep",
            isMissing: false, threadCount: 0, unreadThreadCount: 0, agentState: .idle, isOpen: true,
            lastEditedAt: Date.now.formatted(.iso8601),
            scene: RemoteSceneSummary(
                width: template.width, height: template.height, frameRate: "30/1", duration: 0),
            thumbnailVersion: nil)
        projects.insert(project, at: 0)
        await projectAdded?(project)
        let change = RemoteProjectsChanged(changed: [project], removed: [], order: projects.map(\.id))
        for continuation in continuations.values {
            continuation.yield(change)
        }
        return project
    }

    func hostedRepositories() async throws -> [RemoteHostedRepository] {
        hostedRequests += 1
        if isHoldingHosted {
            await withCheckedContinuation { continuation in
                heldHostedRequests.append(continuation)
            }
        }
        if let hostedError { throw hostedError }
        return hosted
    }

    func openHostedRepository(id: String) async throws -> RemoteProjectOpened {
        openHostedRequests.append(id)
        if let openHostedError { throw openHostedError }
        guard let repository = hosted.first(where: { $0.id == id }) else {
            throw FakeSourceError.unknownHostedRepository
        }
        hosted.removeAll { $0.id == id }
        createdProjects += 1
        let projectName = uniqueName(repository.name)
        let project = RemoteProject(
            id: "created-\(createdProjects)", name: projectName,
            path: "/Users/me/Beutl/\(projectName)/\(projectName).bep",
            isMissing: false, threadCount: 0, unreadThreadCount: 0, agentState: .idle, isOpen: true,
            lastEditedAt: Date.now.formatted(.iso8601),
            scene: RemoteSceneSummary(width: 1920, height: 1080, frameRate: "30/1", duration: 0),
            thumbnailVersion: nil)
        projects.insert(project, at: 0)
        await projectAdded?(project)
        let change = RemoteProjectsChanged(changed: [project], removed: [], order: projects.map(\.id))
        for continuation in continuations.values {
            continuation.yield(change)
        }
        return RemoteProjectOpened(
            project: project, joined: false, scenes: [], threads: [], previewScene: nil, moreThreads: nil)
    }

    private func uniqueName(_ base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = trimmed.isEmpty ? "Project" : trimmed
        var candidate = fallback
        var suffix = 1
        while projects.contains(where: { $0.name == candidate }) {
            suffix += 1
            candidate = "\(fallback)\(suffix)"
        }
        return candidate
    }

    /// Changes the fake's projects and sends the change as `projects/changed` does.
    func send(changed: [RemoteProject] = [], removed: [String] = [], order: [String]? = nil) {
        for project in changed {
            if let index = projects.firstIndex(where: { $0.id == project.id }) {
                projects[index] = project
            } else {
                projects.append(project)
            }
        }
        projects.removeAll { removed.contains($0.id) }
        if let order {
            projects.sort { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
        }
        let change = RemoteProjectsChanged(changed: changed, removed: removed, order: projects.map(\.id))
        for continuation in continuations.values {
            continuation.yield(change)
        }
    }

    func setListError(_ error: (any Error)?) {
        listError = error
    }

    func setTemplateError(_ error: (any Error)?) {
        templateError = error
    }

    func setCreateError(_ error: (any Error)?) {
        createError = error
    }

    func setHostedError(_ error: (any Error)?) {
        hostedError = error
    }

    func setOpenHostedError(_ error: (any Error)?) {
        openHostedError = error
    }

    func setListOverride(_ projects: [RemoteProject]?) {
        listOverride = projects
    }

    func holdTemplates() {
        isHoldingTemplates = true
    }

    func releaseTemplates() {
        isHoldingTemplates = false
        let held = heldTemplateRequests
        heldTemplateRequests = []
        for continuation in held { continuation.resume() }
    }

    func holdHosted() {
        isHoldingHosted = true
    }

    func releaseHosted() {
        isHoldingHosted = false
        let held = heldHostedRequests
        heldHostedRequests = []
        for continuation in held { continuation.resume() }
    }

    private func removeContinuation(_ key: UUID) {
        continuations[key] = nil
    }

    /// A gradient that stands in for a frame of the project.
    private static func drawThumbnail(width: Int, height: Int, hue: Double) -> Data {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = [
                UIColor(hue: hue, saturation: 0.75, brightness: 0.55, alpha: 1).cgColor,
                UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.25,
                        alpha: 1).cgColor,
            ]
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(
                gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            UIColor(white: 1, alpha: 0.18).setFill()
            let r = size.height * 0.28
            context.cgContext.fillEllipse(in: CGRect(
                x: size.width * 0.62 - r, y: size.height * 0.45 - r, width: r * 2, height: r * 2))
        }
        return image.jpegData(compressionQuality: 0.8) ?? Data()
    }
}

enum FakeSourceError: Error {
    case unknownProject
    case noThumbnail
    case unknownTemplate
    case unknownHostedRepository
}

extension FakeProjectListSource {
    /// Templates like a desktop offers: built-in formats and a user template.
    static let sampleTemplates: [RemoteProjectTemplate] = [
        RemoteProjectTemplate(id: "builtin:landscape-hd", name: "Landscape HD", width: 1920, height: 1080,
                              frameRate: "30", isUserTemplate: false, frameLabel: "16:9"),
        RemoteProjectTemplate(id: "builtin:portrait-short", name: "Portrait Short", width: 1080, height: 1920,
                              frameRate: "30", isUserTemplate: false, frameLabel: "9:16"),
        RemoteProjectTemplate(id: "builtin:square", name: "Square", width: 1080, height: 1080,
                              frameRate: "30", isUserTemplate: false, frameLabel: "1:1"),
        RemoteProjectTemplate(id: "builtin:uhd-4k", name: "4K UHD", width: 3840, height: 2160,
                              frameRate: "30", isUserTemplate: false, frameLabel: "16:9 · 4K"),
        RemoteProjectTemplate(id: "builtin:gameplay-60", name: "Gameplay 60", width: 1920, height: 1080,
                              frameRate: "60", isUserTemplate: false, frameLabel: "16:9 · 60p"),
        RemoteProjectTemplate(id: "builtin:cinema", name: "Cinema", width: 2560, height: 1080,
                              frameRate: "24", isUserTemplate: false, frameLabel: "21:9"),
        RemoteProjectTemplate(id: "user:My Intro", name: "My Intro", width: 1920, height: 1080,
                              frameRate: "29.97", isUserTemplate: true),
    ]

    /// Projects like the ones a desktop lists, edited relative to `now`.
    static func sample(
        now: Date = .now, projects: [RemoteProject]? = nil,
        projectAdded: (@Sendable (RemoteProject) async -> Void)? = nil
    ) -> FakeProjectListSource {
        let hues: [String: Double] = [
            "launch-teaser": 0.62, "travel-vlog": 0.05, "podcast-ep12": 0.78, "product-demo": 0.48,
        ]
        return FakeProjectListSource(
            projects: projects ?? sampleProjects(now: now), thumbnailHues: hues,
            hostedRepositories: [
                RemoteHostedRepository(
                    id: "hosted-cloud-short", name: "Cloud Short",
                    updatedAt: now.addingTimeInterval(-3600).formatted(.iso8601)),
            ], projectAdded: projectAdded)
    }

    /// The projects of ``sample(now:projects:projectAdded:)``.
    static func sampleProjects(now: Date = .now) -> [RemoteProject] {
        func ago(_ minutes: Double) -> String {
            now.addingTimeInterval(-minutes * 60).formatted(.iso8601)
        }
        let hd = RemoteSceneSummary(width: 1920, height: 1080, frameRate: "30/1", duration: 83)
        return [
            RemoteProject(
                id: "launch-teaser", name: "Launch Teaser", path: "/Users/me/Beutl/Launch Teaser/Launch Teaser.bep",
                isMissing: false, threadCount: 3, unreadThreadCount: 1, agentState: .working, isOpen: true,
                lastEditedAt: ago(2), scene: hd, thumbnailVersion: "a1"),
            RemoteProject(
                id: "travel-vlog", name: "Kyoto Travel Vlog", path: "/Users/me/Beutl/Kyoto/Kyoto Travel Vlog.bep",
                isMissing: false, threadCount: 2, unreadThreadCount: 2, agentState: .needsApproval, isOpen: false,
                lastEditedAt: ago(45),
                scene: RemoteSceneSummary(width: 3840, height: 2160, frameRate: "30000/1001", duration: 612.5),
                thumbnailVersion: "b7"),
            RemoteProject(
                id: "podcast-ep12", name: "Podcast Episode 12", path: "/Users/me/Beutl/Podcast/Episode 12.bep",
                isMissing: false, threadCount: 1, unreadThreadCount: 0, agentState: .idle, isOpen: true,
                lastEditedAt: ago(20),
                scene: RemoteSceneSummary(width: 1080, height: 1920, frameRate: "60/1", duration: 58),
                thumbnailVersion: "c3"),
            RemoteProject(
                id: "product-demo", name: "Product Demo v2", path: "/Users/me/Beutl/Product Demo v2.bep",
                isMissing: false, threadCount: 0, unreadThreadCount: 0, agentState: .idle, isOpen: false,
                lastEditedAt: ago(60 * 26), scene: hd, thumbnailVersion: "d2"),
            RemoteProject(
                id: "wedding", name: "Wedding Highlights", path: "/Volumes/Archive/Wedding/Wedding Highlights.bep",
                isMissing: true, threadCount: 0, unreadThreadCount: 0, agentState: .idle, isOpen: false),
            RemoteProject(
                id: "title-tests", name: "Title Animation Tests", path: "/Users/me/Beutl/Title Tests.bep",
                isMissing: false, threadCount: 5, unreadThreadCount: 0, agentState: .idle, isOpen: false,
                lastEditedAt: ago(60 * 24 * 6),
                scene: RemoteSceneSummary(width: 1280, height: 720, frameRate: "24000/1001", duration: 3725),
                thumbnailVersion: nil),
        ]
    }
}
