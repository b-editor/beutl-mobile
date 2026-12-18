import Foundation

/// Where the project list comes from: the desktop's `projects/*` methods.
///
/// The screen is built against this protocol so it does not wait for the remote
/// control client (#3). That client implements it with `projects/list`,
/// `projects/thumbnail` and the `projects/changed` notification; until then the
/// app runs on ``FakeProjectListSource``.
protocol ProjectListSource: Sendable {
    /// `projects/list`: the host's recent projects, most recent first.
    func listProjects() async throws -> [RemoteProject]

    /// `projects/thumbnail`: the thumbnail of a project, its longest side at most
    /// `maxSize` pixels. Pass the version already held; while it is current the host
    /// answers without a picture.
    func thumbnail(id: String, maxSize: Int, version: String?) async throws -> RemoteThumbnail

    /// `projects/changed` notifications. Subscribe before the first ``listProjects()``
    /// so no change after it is missed.
    func changes() async -> AsyncStream<RemoteProjectsChanged>

    /// `projects/templates`: the built-in formats and the host's user templates.
    func templates() async throws -> [RemoteProjectTemplate]

    /// `projects/create`: creates a project from a template on the host and returns its new entry.
    func createProject(templateId: String, name: String?) async throws -> RemoteProject

    /// `projects/hosted`: the signed-in host account's hosted repositories that are not cloned on the host yet.
    func hostedRepositories() async throws -> [RemoteHostedRepository]

    /// `projects/hosted/open`: clones the hosted repository on the host when needed, opens its project and returns it.
    func openHostedRepository(id: String) async throws -> RemoteProjectOpened
}

extension ProjectListSource {
    func templates() async throws -> [RemoteProjectTemplate] {
        throw RemoteProjectsUnsupportedError()
    }

    func createProject(templateId: String, name: String?) async throws -> RemoteProject {
        throw RemoteProjectsUnsupportedError()
    }

    func hostedRepositories() async throws -> [RemoteHostedRepository] {
        throw RemoteProjectsUnsupportedError()
    }

    func openHostedRepository(id: String) async throws -> RemoteProjectOpened {
        throw RemoteProjectsUnsupportedError()
    }
}
