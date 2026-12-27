import Foundation

/// The demo's desktop: the sample projects, threads and scenes, held together so that what the user does on one screen
/// shows on the others.
enum DemoDesktop {
    /// - Parameter pace: how long each step of the agent and of an export takes.
    @MainActor
    static func makeStatus(now: Date = .now, pace: Duration = .milliseconds(800)) -> FakeRemoteControlStatus {
        var threads = FakeAgentSource.sampleThreads(now: now)
        // Many long replies in Japanese, there to measure the feed with.
        threads["title-tests"] = nil
        let list = FakeProjectListSource.sampleProjects(now: now).map { project in
            project.counting((threads[project.id] ?? []).map(\.summary))
        }
        let agent = FakeAgentSource(projects: list, threads: threads)
        let preview = FakePreviewSource.sample()
        let projects = FakeProjectListSource.sample(now: now, projects: list) { project in
            await agent.addProject(project)
            preview.addProject(project)
        }
        return FakeRemoteControlStatus(
            onlinePeers: FakeData.peers, deviceFingerprint: FakeData.phone, projects: projects,
            agent: DemoAgentSource(threads: agent, projects: projects, preview: preview, pace: pace),
            preview: preview)
    }
}

extension RemoteProject {
    /// The project with the counts and the state of its threads, as the desktop lists it.
    func counting(_ threads: [RemoteThreadSummary]) -> RemoteProject {
        var project = self
        let threads = threads.filter { !$0.isArchived }
        project.threadCount = threads.count
        project.unreadThreadCount = threads.count { $0.isUnread }
        project.agentState = if threads.contains(where: { $0.state == .needsApproval }) {
            .needsApproval
        } else if threads.contains(where: { $0.state == .working }) {
            .working
        } else {
            .idle
        }
        return project
    }
}
