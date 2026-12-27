import Foundation
import SwiftUI
import Synchronization

/// A ``PreviewSource`` that plays made-up scenes without a desktop, for screenshots and SwiftUI previews. It keeps a
/// playhead as the desktop does (seeks and steps land on frames, the end pauses on the last frame), answers offers at
/// once, and its peer draws a generated picture that follows the playhead. Each scene has a made-up timeline.
actor FakePreviewSource: PreviewSource {
    struct Scene: Sendable {
        var path: String
        var title: String
        var width: Int
        var height: Int
        var frameRate: String
        var duration: Double
        var hue: Double
        /// The scene's timeline.
        var tracks: [RemoteTimelineTrack] = []
        /// How many elements the desktop says the scene has, when it left some out of the overview.
        var elementCount: Int?
    }

    private struct Playback {
        var scene: Scene
        var isPlaying = false
        /// The playhead at `anchorTime`.
        var anchor: Double
        var anchorTime: TimeInterval
        var resolution: RemotePlaybackResolution = .full
        var quality: RemotePreviewQuality = .full
        var isStreaming = false
    }

    private let scenes: Mutex<[String: [Scene]]>
    private var playbacks: [String: Playback] = [:]
    private var watchers: [UUID: (project: String, continuation: AsyncStream<PreviewEvent>.Continuation)] = [:]
    private var endTasks: [String: Task<Void, Never>] = [:]
    private let start: [String: Double]
    /// The scene each project's timeline subscription watches.
    private var timelineScenes: [String: String] = [:]

    /// - Parameters:
    ///   - scenes: each project's scenes, the one the project opens with first.
    ///   - start: where each project's playhead starts, in seconds.
    init(scenes: [String: [Scene]], start: [String: Double] = [:]) {
        self.scenes = Mutex(scenes)
        self.start = start
    }

    /// Adds empty scenes of the project's size, for one the desktop has just made: the two that ``FakeAgentSource``
    /// opens every project with.
    nonisolated func addProject(_ project: RemoteProject) {
        let added = ["Main.scene", "Scenes/Intro.scene"].map { path in
            Scene(
                path: path, title: project.name, width: project.scene?.width ?? 1920,
                height: project.scene?.height ?? 1080, frameRate: project.scene?.frameRate ?? "30/1", duration: 10,
                hue: 0.6)
        }
        scenes.withLock { $0[project.id] = added }
    }

    private nonisolated func scenes(of projectId: String) -> [Scene]? {
        scenes.withLock { $0[projectId] }
    }

    // MARK: PreviewSource

    func state(projectId: String, scene: String?) async throws -> RemotePlaybackState {
        var playback = try playback(projectId)
        if let scene, scene != playback.scene.path {
            guard let next = scenes(of: projectId)?.first(where: { $0.path == scene }) else {
                throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The project has no such scene.")
            }
            playback = Playback(scene: next, anchor: 0, anchorTime: now, resolution: playback.resolution,
                                isStreaming: playback.isStreaming)
            playbacks[projectId] = playback
            return changed(projectId)
        }
        return state(projectId, playback)
    }

    func play(projectId: String) async throws -> RemotePlaybackState {
        var playback = try playback(projectId)
        if !playback.isPlaying {
            let position = position(playback)
            playback.anchor = position >= lastFrame(playback.scene) ? 0 : position
            playback.anchorTime = now
            playback.isPlaying = true
            playbacks[projectId] = playback
            scheduleEnd(projectId)
        }
        return changed(projectId)
    }

    func pause(projectId: String) async throws -> RemotePlaybackState {
        _ = try playback(projectId)
        pauseNow(projectId)
        return changed(projectId)
    }

    func seek(projectId: String, time: Double) async throws -> RemotePlaybackState {
        var playback = try playback(projectId)
        playback.anchor = frameAtOrBefore(max(0, time), playback.scene)
        playback.anchorTime = now
        playbacks[projectId] = playback
        if playback.isPlaying { scheduleEnd(projectId) }
        return changed(projectId)
    }

    func step(projectId: String, frames: Int) async throws -> RemotePlaybackState {
        _ = try playback(projectId)
        pauseNow(projectId)
        guard var playback = playbacks[projectId] else { return changed(projectId) }
        let rate = PreviewFrameRate(playback.scene.frameRate)
        let frame = rate.frame(at: playback.anchor) + frames
        playback.anchor = frameAtOrBefore(rate.time(ofFrame: max(0, frame)), playback.scene)
        playbacks[projectId] = playback
        return changed(projectId)
    }

    func setResolution(projectId: String, resolution: RemotePlaybackResolution) async throws -> RemotePlaybackState {
        var playback = try playback(projectId)
        playback.resolution = resolution
        playbacks[projectId] = playback
        return changed(projectId)
    }

    func offer(_ params: RemotePreviewOfferParams) async throws {
        var playback = try playback(params.projectId)
        playback.isStreaming = true
        playbacks[params.projectId] = playback
        let id = params.projectId, connection = params.connectionId
        broadcast(id, .signal(RemotePreviewSignal(
            projectId: id, type: .answer, connectionId: connection, sdp: "v=0\r\n", hdr: false)))
        broadcast(id, .signal(RemotePreviewSignal(
            projectId: id, type: .state, connectionId: connection, state: "connected")))
        _ = changed(id)
    }

    func candidate(_ params: RemotePreviewCandidateParams) async throws {}

    func setQuality(projectId: String, mode: RemotePreviewQuality) async throws {
        var playback = try playback(projectId)
        playback.quality = mode
        playbacks[projectId] = playback
    }

    func close(projectId: String) async {
        guard var playback = playbacks[projectId] else { return }
        playback.isStreaming = false
        playbacks[projectId] = playback
        _ = changed(projectId)
    }

    func subscribeTimeline(projectId: String, scene: String?) async throws -> RemoteTimelineOverview {
        let playback = try playback(projectId)
        let path = scene ?? playback.scene.path
        guard let scene = scenes(of: projectId)?.first(where: { $0.path == path }) else {
            throw RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "The project has no such scene.")
        }
        timelineScenes[projectId] = path
        return Self.overview(projectId, scene)
    }

    func unsubscribeTimeline(projectId: String) async {
        timelineScenes[projectId] = nil
    }

    /// The timeline the desktop would send for a scene.
    static func overview(_ projectId: String, _ scene: Scene) -> RemoteTimelineOverview {
        let count = scene.tracks.reduce(0) { $0 + $1.elements.count }
        return RemoteTimelineOverview(
            projectId: projectId, scene: scene.path, duration: scene.duration, frameRate: scene.frameRate,
            tracks: scene.tracks, elementCount: max(count, scene.elementCount ?? count),
            isTruncated: (scene.elementCount ?? count) > count)
    }

    func events(projectId: String) async -> AsyncStream<PreviewEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: PreviewEvent.self)
        let key = UUID()
        watchers[key] = (projectId, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeWatcher(key) }
        }
        return stream
    }

    @MainActor func makePeer(projectId: String, iceServers: [RemoteIceServer], relayOnly: Bool) -> any PreviewPeer {
        let scene = scenes(of: projectId)?.first
        return FakePreviewPeer(
            picture: picture(for: projectId), width: scene?.width ?? 1920, height: scene?.height ?? 1080)
    }

    /// The picture a fake peer draws for a project.
    nonisolated func picture(for projectId: String) -> PreviewPicture {
        let scene = scenes(of: projectId)?.first
        return .pattern(hue: scene?.hue ?? 0.6, title: scene?.title ?? "")
    }

    // MARK: Playhead

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func playback(_ projectId: String) throws -> Playback {
        if let playback = playbacks[projectId] { return playback }
        guard let scene = scenes(of: projectId)?.first else {
            throw RemoteRPCError(code: AgentActionError.projectNotLoaded, message: "The project is not loaded.")
        }
        let playback = Playback(scene: scene, anchor: frameAtOrBefore(start[projectId] ?? 0, scene), anchorTime: now)
        playbacks[projectId] = playback
        return playback
    }

    private func position(_ playback: Playback) -> Double {
        guard playback.isPlaying else { return min(playback.anchor, lastFrame(playback.scene)) }
        return min(playback.anchor + now - playback.anchorTime, lastFrame(playback.scene))
    }

    private func lastFrame(_ scene: Scene) -> Double {
        PreviewFrameRate(scene.frameRate).lastFrameTime(duration: scene.duration)
    }

    private func frameAtOrBefore(_ time: Double, _ scene: Scene) -> Double {
        let rate = PreviewFrameRate(scene.frameRate)
        return min(rate.time(ofFrame: rate.frame(at: time)), lastFrame(scene))
    }

    private func pauseNow(_ projectId: String) {
        guard var playback = playbacks[projectId], playback.isPlaying else { return }
        playback.anchor = frameAtOrBefore(position(playback), playback.scene)
        playback.isPlaying = false
        playbacks[projectId] = playback
        endTasks[projectId]?.cancel()
    }

    /// Pauses on the last frame when playback reaches it, as the desktop does.
    private func scheduleEnd(_ projectId: String) {
        endTasks[projectId]?.cancel()
        guard let playback = playbacks[projectId], playback.isPlaying else { return }
        let remaining = max(0, lastFrame(playback.scene) - position(playback))
        endTasks[projectId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            await self?.reachEnd(projectId)
        }
    }

    private func reachEnd(_ projectId: String) {
        guard var playback = playbacks[projectId], playback.isPlaying else { return }
        playback.anchor = lastFrame(playback.scene)
        playback.isPlaying = false
        playbacks[projectId] = playback
        _ = changed(projectId)
    }

    private func state(_ projectId: String, _ playback: Playback) -> RemotePlaybackState {
        let scene = playback.scene
        let choices: [(RemotePlaybackResolution, Double)] = [(.full, 1), (.half, 0.5), (.quarter, 0.25)]
        return RemotePlaybackState(
            projectId: projectId, scene: scene.path, isPlaying: playback.isPlaying, position: position(playback),
            duration: scene.duration, frameRate: scene.frameRate, resolution: playback.resolution,
            resolutions: choices.map {
                RemotePlaybackResolutionChoice(
                    resolution: $0.0, width: max(1, Int((Double(scene.width) * $0.1).rounded())),
                    height: max(1, Int((Double(scene.height) * $0.1).rounded())))
            },
            quality: playback.quality, isStreaming: playback.isStreaming)
    }

    /// Sends `playback/changed` and returns the state.
    private func changed(_ projectId: String) -> RemotePlaybackState {
        guard let playback = playbacks[projectId] else {
            preconditionFailure("No playback for \(projectId)")
        }
        let state = state(projectId, playback)
        broadcast(projectId, .changed(state))
        return state
    }

    private func broadcast(_ projectId: String, _ event: PreviewEvent) {
        for watcher in watchers.values where watcher.project == projectId {
            watcher.continuation.yield(event)
        }
    }

    private func removeWatcher(_ key: UUID) {
        watchers[key] = nil
    }
}

extension FakePreviewSource {
    /// A scene for each sample project (``FakeProjectListSource/sample()``), part-way through, each with a timeline.
    /// The vlog's main scene is too large for one overview, as a long project's can be.
    static func sample() -> FakePreviewSource {
        func scene(_ title: String, _ width: Int, _ height: Int, _ rate: String, _ duration: Double, hue: Double,
                   seed: UInt64, tracks: [RemoteTimelineTrack]? = nil, elementCount: Int? = nil) -> [Scene]
        {
            [
                Scene(path: "Main.scene", title: title, width: width, height: height, frameRate: rate,
                      duration: duration, hue: hue,
                      tracks: tracks ?? FakeTimelineSamples.generic(duration: duration, seed: seed),
                      elementCount: elementCount),
                Scene(path: "Scenes/Intro.scene", title: title, width: width, height: height, frameRate: rate,
                      duration: 12, hue: (hue + 0.3).truncatingRemainder(dividingBy: 1),
                      tracks: FakeTimelineSamples.generic(duration: 12, seed: seed + 100)),
            ]
        }
        let vlog = FakeTimelineSamples.travelVlog(duration: 612.5)
        return FakePreviewSource(
            scenes: [
                "launch-teaser": scene("Launch Teaser", 1920, 1080, "30/1", 45, hue: 0.62, seed: 1,
                                       tracks: FakeTimelineSamples.launchTeaser),
                "travel-vlog": scene("Kyoto Travel Vlog", 3840, 2160, "30000/1001", 612.5, hue: 0.05, seed: 2,
                                     tracks: vlog, elementCount: vlog.reduce(0) { $0 + $1.elements.count } + 148),
                "podcast-ep12": scene("Podcast Episode 12", 1080, 1920, "60/1", 58, hue: 0.78, seed: 3),
                "product-demo": scene("Product Demo v2", 1920, 1080, "30/1", 92, hue: 0.52, seed: 4),
                "title-tests": scene("Title Animation Tests", 1280, 720, "24000/1001", 3725, hue: 0.12, seed: 5),
            ],
            start: ["launch-teaser": 12.4, "travel-vlog": 184.2, "product-demo": 31])
    }
}

/// The fake source's peer: it "connects" once it has the answer and draws a generated picture.
@MainActor
final class FakePreviewPeer: PreviewPeer {
    let events: AsyncStream<PreviewPeerEvent>
    private let continuation: AsyncStream<PreviewPeerEvent>.Continuation
    let frames: AsyncStream<UIImage>
    private let frameContinuation: AsyncStream<UIImage>.Continuation
    let picture: PreviewPicture
    private let frame: UIImage?

    init(picture: PreviewPicture, width: Int = 1920, height: Int = 1080) {
        self.picture = picture
        (events, continuation) = AsyncStream.makeStream(of: PreviewPeerEvent.self)
        (frames, frameContinuation) = AsyncStream.makeStream(of: UIImage.self)
        if case .pattern(let hue, let title) = picture {
            let scale = 640 / CGFloat(max(width, height, 1))
            frame = Self.pictureFrame(
                hue: hue, title: title, size: CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale))
        } else {
            frame = nil
        }
    }

    func makeOffer() async throws -> String {
        continuation.yield(.state(.connecting))
        return "v=0\r\n"
    }

    func setAnswer(_ sdp: String) async throws {
        continuation.yield(.state(.connected))
        if let frame { frameContinuation.yield(frame) }
    }

    func addCandidate(_ candidate: String, sdpMid: String?) async throws {}

    func setMuted(_ isMuted: Bool) {}

    func close() {
        continuation.finish()
        frameContinuation.finish()
    }

    /// A still of the picture in the scene's shape, for the agent screen's backdrop and until the peer is live.
    private static func pictureFrame(hue: Double, title: String, size: CGSize) -> UIImage? {
        let frame = PreviewPatternFrame(hue: hue, title: title, time: 0, duration: 0, frameRate: PreviewFrameRate("30/1"))
        let renderer = ImageRenderer(content: frame.frame(width: size.width, height: size.height))
        renderer.scale = 1
        return renderer.uiImage
    }
}
