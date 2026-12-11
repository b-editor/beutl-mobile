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
}
