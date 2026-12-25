import Foundation
import Observation
import UIKit

/// The state behind the preview screen: the phone's playback of a project on the desktop and the WebRTC stream that
/// shows it.
///
/// ``run()`` fetches the playback, offers a stream and follows the desktop's notifications until its task is
/// cancelled, which closes the stream (`preview/close`). Signaling follows b-editor/beutl
/// `docs/remote-control/README.md`, "Playback": the offer goes out with a new connection ID, the phone's ICE candidates
/// follow once the desktop has taken the offer, and the desktop's answer and candidates arrive as `preview/signal`
/// tagged with that ID; signals for an older attempt are dropped. A failed stream is offered again after a delay.
///
/// While it runs it also watches the played scene's timeline (`timeline/subscribe`), follows scene switches by
/// subscribing again with the new scene, and unsubscribes when it stops. The stream stays open while the project is
/// open, at the quality that ``PreviewDataUse`` picks for the network, the agent and the playback.
@MainActor
@Observable
final class PreviewModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    enum StreamState: Equatable {
        case idle
        case connecting
        case live
        case failed(String)
    }

    let projectId: String
    @ObservationIgnored let source: any PreviewSource

    private(set) var loadState: LoadState = .loading
    /// The playback as the desktop last sent it.
    private(set) var playback: RemotePlaybackState?
    /// When ``playback`` arrived, on ``clock``: a playing playhead moves on from there.
    private(set) var playbackReceivedAt: TimeInterval = 0
    private(set) var stream: StreamState = .idle
    /// What the stream draws.
    private(set) var picture: PreviewPicture = .none
    /// The stream's latest frame, for the agent screen's blurred backdrop and the shared swipe picture. Kept while
    /// the stream runs; nil before the first frame and after it stops.
    private(set) var liveFrame: UIImage?
    /// Why the last playback action failed, until the next one.
    private(set) var actionError: String?
    /// The position the scrubber is dragged to, while it is.
    private(set) var scrubPosition: Double?
    /// The current stream attempt's ID (`preview/offer`).
    private(set) var connectionId: String?
    /// The played scene's tracks and elements, as the desktop last sent them; nil until they arrive, and when the
    /// desktop sends none.
    private(set) var timeline: RemoteTimelineOverview?

    @ObservationIgnored private let clock: @MainActor () -> TimeInterval
    @ObservationIgnored private let iceServers: [RemoteIceServer]
    @ObservationIgnored private let retryDelays: [Duration]
    @ObservationIgnored private let makeConnectionId: @MainActor () -> String
    @ObservationIgnored private var peer: (any PreviewPeer)?
    @ObservationIgnored private var peerTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// The Try Again button's attempt.
    @ObservationIgnored private var tryAgainTask: Task<Void, Never>?
    /// The task that sends the seeks, one at a time.
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    /// The last attempt failed at the connection level, so the next offer tries TURN.
    @ObservationIgnored private var turnNeeded = false
    /// The desktop has taken the current offer: candidates may follow it.
    @ObservationIgnored private var offerAccepted = false
    @ObservationIgnored private var localCandidates: [PreviewCandidate] = []
    /// The peer has the desktop's answer: its candidates may be added.
    @ObservationIgnored private var hasAnswer = false
    @ObservationIgnored private var remoteCandidates: [PreviewCandidate] = []
    /// The target of a seek waiting for the one in flight.
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var isRunning = false
    /// Runs started while an earlier one was still closing wait here for it to finish.
    @ObservationIgnored private var runWaiters: [CheckedContinuation<Void, Never>] = []
    /// The scene `timeline/subscribe` last asked for; nil while there is no subscription.
    @ObservationIgnored private var timelineScene: String?
    /// The desktop has no `timeline` methods: never ask again.
    @ObservationIgnored private var timelineUnsupported = false
    @ObservationIgnored private let settings: PreviewSettings
    /// How much data the stream may use, and whether its sound is off; remembered for every project and launch.
    private(set) var dataUse: PreviewDataUse
    private(set) var isMuted: Bool
    /// Whether the phone's network is one to save data on, and whether an agent works on the project. The screen
    /// keeps both up to date.
    @ObservationIgnored var isMetered = false { didSet { sendQualityIfNeeded() } }
    @ObservationIgnored var agentWorks = false { didSet { sendQualityIfNeeded() } }
    /// The scene is about to play: the quality for playing goes out first.
    @ObservationIgnored private var isStarting = false
    /// The desktop has ``RemotePreviewQuality/reduced``, until one older than this app turns it down.
    private(set) var hasReducedQuality = true
    /// The quality the desktop took for the current stream; nil while that is not known.
    @ObservationIgnored private var sentQuality: RemotePreviewQuality?
    /// The task that sends the quality, one request at a time.
    @ObservationIgnored private var qualityTask: Task<Void, any Error>?

    init(
        projectId: String, source: any PreviewSource, iceServers: [RemoteIceServer] = PreviewIceServers.standard,
        settings: PreviewSettings = PreviewSettings(),
        retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)],
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        makeConnectionId: @escaping @MainActor () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.projectId = projectId
        self.source = source
        self.iceServers = iceServers
        self.settings = settings
        dataUse = settings.dataUse
        isMuted = settings.isMuted
        self.retryDelays = retryDelays
        self.clock = clock
        self.makeConnectionId = makeConnectionId
    }

    // MARK: Playhead

    var frameRate: PreviewFrameRate { PreviewFrameRate(playback?.frameRate ?? "30/1") }
    var duration: Double { playback?.duration ?? 0 }
    var lastFrameTime: Double { frameRate.lastFrameTime(duration: duration) }
    var isPlaying: Bool { playback?.isPlaying ?? false }

    /// The playhead now: the scrubber's while it is dragged, else the desktop's, moved on in real time while playing.
    func position(at now: TimeInterval) -> Double {
        if let scrubPosition { return scrubPosition }
        guard let playback else { return 0 }
        guard playback.isPlaying else { return playback.position }
        return min(max(0, playback.position + (now - playbackReceivedAt)), lastFrameTime)
    }

    var currentPosition: Double { position(at: clock()) }

    /// The size the scene is rendered at now.
    var currentResolution: RemotePlaybackResolutionChoice? {
        guard let playback else { return nil }
        return playback.resolutions.first { $0.resolution == playback.resolution }
    }

    /// The scene's aspect ratio, for the picture's frame; 16:9 until it is known.
    var aspectRatio: Double {
        guard let full = playback?.resolutions.first(where: { $0.resolution == .full }) ?? currentResolution,
              full.width > 0, full.height > 0 else { return 16.0 / 9.0 }
        return Double(full.width) / Double(full.height)
    }

    // MARK: Running

    /// Fetches the playback, opens the stream and follows the desktop until the task is cancelled, then closes the
    /// stream. A call made while an earlier run is still closing waits for it and then starts again.
    func run() async {
        if isRunning {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                runWaiters.append(continuation)
            }
        }
        guard !Task.isCancelled else { return }
        isRunning = true
        failures = 0
        turnNeeded = false
        defer {
            isRunning = false
            let waiters = runWaiters
            runWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        let events = await source.events(projectId: projectId)
        await load()
        if playback != nil { await startStream() }
        await followTimeline()
        for await event in events {
            await handle(event)
        }
        tryAgainTask?.cancel()
        tryAgainTask = nil
        seekTask?.cancel()
        pendingSeek = nil
        retryTask?.cancel()
        retryTask = nil
        // The task is cancelled: leave, outside the cancelled task so the requests go out.
        let hadStream = connectionId != nil
        let hadTimeline = timelineScene != nil
        closePeer()
        connectionId = nil
        stream = .idle
        liveFrame = nil
        timelineScene = nil
        offerAccepted = false
        sentQuality = nil
        // A request that waits for the connection must not reach the project's next stream.
        qualityTask?.cancel()
        _ = await qualityTask?.result
        if hadStream || hadTimeline {
            let source = source, projectId = projectId
            let cleanup = Task.detached {
                if hadTimeline { await source.unsubscribeTimeline(projectId: projectId) }
                if hadStream { await source.close(projectId: projectId) }
            }
            // Keep `isRunning` up (and with it any run waiting to start) until the old stream and timeline are
            // closed: `preview/close` names only the project, so a new offer must wait for it.
            await cleanup.value
        }
    }

    /// Fetches the playback again, as after a failure.
    func load(scene: String? = nil) async {
        // Opening the project on a new session can race this; the desktop then answers that it is not open yet.
        for attempt in 0..<4 {
            do {
                apply(try await source.state(projectId: projectId, scene: scene))
                loadState = .loaded
                return
            } catch is CancellationError {
                return
            } catch {
                if (error as? RemoteRPCError)?.code == AgentActionError.projectNotLoaded, attempt < 3 {
                    try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
                    continue
                }
                if playback == nil { loadState = .failed(Self.message(error)) }
                return
            }
        }
    }

    /// Tries the stream again now, as the Retry button does.
    func retry() async {
        failures = 0
        turnNeeded = false
        if playback == nil { await load() }
        // The preview may have closed while the state was on its way.
        guard isRunning, !Task.isCancelled else { return }
        if playback != nil { await startStream() }
        await followTimeline()
    }

    /// Starts ``retry()`` for the Try Again button; leaving the preview cancels it.
    func tryAgain() {
        tryAgainTask?.cancel()
        tryAgainTask = Task { await retry() }
    }

    // MARK: Quality

    /// The stream quality to ask the desktop for now.
    var requestedQuality: RemotePreviewQuality {
        dataUse.quality(
            isMetered: isMetered, agentWorks: agentWorks, isPlaying: isPlaying || isStarting,
            hasReduced: hasReducedQuality)
    }

    func setDataUse(_ use: PreviewDataUse) {
        dataUse = use
        settings.dataUse = use
        peer?.setMuted(isSilent)
        sendQualityIfNeeded()
    }

    /// The desktop has a stream at another quality than ``requestedQuality``, or may have.
    private var needsQuality: Bool { isRunning && offerAccepted && sentQuality != requestedQuality }

    /// Asks the desktop for ``requestedQuality`` until it has it, and returns the task that does. When a request
    /// fails, as after too long without a connection, the next change or stream asks again.
    @discardableResult
    private func sendQualityIfNeeded() -> Task<Void, any Error>? {
        if qualityTask == nil, needsQuality {
            qualityTask = Task {
                defer { qualityTask = nil }
                while needsQuality {
                    let mode = requestedQuality, connection = connectionId
                    // A request that fails may have reached the desktop all the same.
                    sentQuality = nil
                    do {
                        try await source.setQuality(projectId: projectId, mode: mode)
                    } catch is RemoteReducedQualityUnsupportedError {
                        // The quality an older desktop has instead goes out next. When that one has no sound, the phone
                        // is silent at once, as the mute button says.
                        hasReducedQuality = false
                        peer?.setMuted(isSilent)
                    } catch let error as RemoteRPCError where error.code == RemoteErrorCodes.methodNotFound {
                        // An older desktop keeps the stream it has.
                    } catch where connectionId != connection && !Task.isCancelled {
                        // Another stream took its place meanwhile and is asked for next.
                    }
                    if connectionId == connection { sentQuality = mode }
                }
            }
        }
        return qualityTask
    }

    // MARK: Sound

    /// Whether the stream's sound is off: the user muted it, or the stream has none.
    var isSilent: Bool { isMuted || lacksSound }

    /// A desktop without ``RemotePreviewQuality/reduced`` leaves the sound out to save data.
    var lacksSound: Bool { dataUse == .saving && !hasReducedQuality }

    func setMuted(_ isMuted: Bool) {
        self.isMuted = isMuted
        settings.isMuted = isMuted
        peer?.setMuted(isSilent)
    }

    // MARK: Actions

    /// Pauses the phone's playhead if needed and returns the shown frame and its scene time for an instruction.
    func captureFrameForAnnotation() async -> (image: UIImage, time: Double)? {
        if isPlaying {
            guard await act({ [projectId] source in
                try await source.pause(projectId: projectId)
            }) else { return nil }
        }
        guard !isPlaying, let image = liveFrame, stream == .live else { return nil }
        let time = playback?.position ?? currentPosition
        return (image, min(max(0, time), max(duration, 0)))
    }

    func togglePlay() async {
        guard !isPlaying else {
            await act { [projectId] in try await $0.pause(projectId: projectId) }
            return
        }
        // The desktop runs requests side by side and sends no sound at the lower quality: raising it first keeps the
        // start of the scene's sound.
        isStarting = true
        let raising = sendQualityIfNeeded()
        await act { [projectId] source in
            try await raising?.value
            return try await source.play(projectId: projectId)
        }
        isStarting = false
        sendQualityIfNeeded()
    }

    func step(by frames: Int) async {
        await act { [projectId] in try await $0.step(projectId: projectId, frames: frames) }
    }

    func setResolution(_ resolution: RemotePlaybackResolution) async {
        guard resolution != playback?.resolution else { return }
        await act { [projectId] in try await $0.setResolution(projectId: projectId, resolution: resolution) }
    }

    /// Plays another scene of the project, from its start.
    func selectScene(_ path: String) async {
        guard path != playback?.scene else { return }
        // `playback/seek` names no scene: a seek still waiting would move the new scene's playhead.
        pendingSeek = nil
        await act { [projectId] in try await $0.state(projectId: projectId, scene: path) }
    }

    /// Moves the scrubber. The desktop seeks to each position, one request at a time: while one is out, only the
    /// latest position waits for it.
    func scrub(to seconds: Double) {
        scrubPosition = min(max(0, seconds), lastFrameTime)
        Task { await seek(to: seconds) }
    }

    /// Lets go of the scrubber, after its last seek.
    func endScrub() async {
        if let scrubPosition { await seek(to: scrubPosition) }
        while isSeeking || pendingSeek != nil {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
        scrubPosition = nil
    }

    func seek(to seconds: Double) async {
        let target = min(max(0, seconds), lastFrameTime)
        if isSeeking {
            pendingSeek = target
            return
        }
        isSeeking = true
        // Its own task, so that leaving the preview stops it whoever started it.
        let task = Task {
            defer { isSeeking = false }
            var next: Double? = target
            while let time = next, !Task.isCancelled {
                pendingSeek = nil
                await act { [projectId] in try await $0.seek(projectId: projectId, time: time) }
                next = pendingSeek
            }
        }
        seekTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Seeks to where an element of the timeline starts; one that starts before the scene seeks to its start.
    func seek(toElement element: RemoteTimelineElement) async {
        await seek(to: element.start.isFinite ? max(0, element.start) : 0)
    }

    @discardableResult
    private func act(_ action: @Sendable (any PreviewSource) async throws -> RemotePlaybackState) async -> Bool {
        var succeeded = false
        do {
            apply(try await action(source))
            actionError = nil
            succeeded = true
        } catch is CancellationError {
            await followTimeline()
            return false
        } catch {
            actionError = Self.message(error)
        }
        await followTimeline()
        return succeeded
    }

    func dismissActionError() {
        actionError = nil
    }

    // MARK: Desktop events

    func handle(_ event: PreviewEvent) async {
        switch event {
        case .changed(let state):
            apply(state)
            await followTimeline()
        case .signal(let signal):
            await handle(signal)
        case .timeline(let overview):
            // An overview of the scene played before a switch is stale.
            guard overview.projectId == projectId, overview.scene == timelineScene else { return }
            timeline = overview
        case .resync:
            // The desktop forgot the playback, its stream and the timeline subscription. The new session may also
            // be a different desktop build, so whether it has `timeline` is asked again, and the old overview goes.
            timelineScene = nil
            timelineUnsupported = false
            timeline = nil
            await load()
            if playback != nil {
                failures = 0
                await startStream()
            }
            await followTimeline()
        }
    }

    // MARK: Timeline

    /// Subscribes to the played scene's timeline when it is not the one subscribed to: at the start, after a scene
    /// switch and after the desktop started a new session. A desktop without the `timeline` methods shows none.
    func followTimeline() async {
        guard isRunning, !timelineUnsupported, let scene = playback?.scene, scene != timelineScene else { return }
        timelineScene = scene
        if timeline?.scene != scene { timeline = nil }
        do {
            let overview = try await source.subscribeTimeline(projectId: projectId, scene: scene)
            guard isRunning, timelineScene == scene, overview.projectId == projectId else { return }
            timeline = overview
        } catch is CancellationError {
        } catch {
            // The preview works without the timeline: no message. A failed scene is not asked for again until the
            // scene changes or the desktop starts a new session.
            if error is RemoteTimelineUnsupportedError
                || [RemoteErrorCodes.methodNotFound, RemoteErrorCodes.capabilityNotNegotiated]
                .contains((error as? RemoteRPCError)?.code)
            {
                timelineUnsupported = true
            }
        }
    }

    /// "Showing 120 of 3,400 elements" when the desktop left elements out of the overview to fit one message.
    static func truncationNote(_ overview: RemoteTimelineOverview) -> String? {
        guard overview.isTruncated else { return nil }
        let shown = overview.tracks.reduce(0) { $0 + $1.elements.count }
        let total = max(overview.elementCount, shown)
        return String(localized: "Showing \(shown.formatted()) of \(total.formatted()) elements")
    }

    private func apply(_ state: RemotePlaybackState) {
        guard state.projectId == projectId else { return }
        if let playback, state.scene != playback.scene {
            pendingSeek = nil
            liveFrame = nil
        }
        playback = state
        playbackReceivedAt = clock()
        sendQualityIfNeeded()
    }

    private func handle(_ signal: RemotePreviewSignal) async {
        // A signal for an older attempt is stale; one without an ID is about the whole stream.
        guard signal.projectId == projectId, peer != nil else { return }
        if let id = signal.connectionId, id != connectionId { return }
        switch signal.type {
        case .answer:
            guard let sdp = signal.sdp, let peer, !hasAnswer else { return }
            let id = connectionId
            do {
                try await peer.setAnswer(sdp)
            } catch {
                if id == connectionId { fail(String(localized: "The desktop’s answer could not be used.")) }
                return
            }
            guard id == connectionId else { return }
            hasAnswer = true
            let waiting = remoteCandidates
            remoteCandidates = []
            for candidate in waiting {
                try? await peer.addCandidate(candidate.candidate, sdpMid: candidate.sdpMid)
            }
        case .candidate:
            guard let line = signal.candidate, !line.isEmpty else { return }
            let candidate = PreviewCandidate(candidate: line, sdpMid: signal.sdpMid)
            if hasAnswer, let peer {
                try? await peer.addCandidate(candidate.candidate, sdpMid: candidate.sdpMid)
            } else {
                remoteCandidates.append(candidate)
            }
        case .state:
            // The phone's own peer reports its state; the desktop's matters only when it gives up.
            if signal.state == "failed" {
                turnNeeded = true
                fail(String(localized: "The stream from the desktop stopped."))
            }
        case .error:
            fail(Self.streamError(signal.message))
        }
    }

    // MARK: Stream

    /// Offers a new stream, replacing any earlier peer.
    func startStream() async {
        retryTask?.cancel()
        retryTask = nil
        closePeer()
        let id = makeConnectionId()
        connectionId = id
        offerAccepted = false
        sentQuality = nil
        hasReducedQuality = true
        hasAnswer = false
        localCandidates = []
        remoteCandidates = []
        stream = .connecting
        var servers = iceServers
        var relayOnly = false
        let tryTurn = turnNeeded
        turnNeeded = false
        if tryTurn {
            do {
                let turn = try await source.turnIceServers()
                let hasRelay = turn.contains { server in
                    server.urls.contains { url in
                        url.hasPrefix("turn:") || url.hasPrefix("turns:")
                    }
                }
                if hasRelay {
                    servers = turn
                    relayOnly = true
                }
            } catch is CancellationError {
                return
            } catch {
                // STUN can still connect on a direct path; the next connection failure asks again.
            }
            guard connectionId == id else { return }
        }
        let peer = source.makePeer(projectId: projectId, iceServers: servers, relayOnly: relayOnly)
        self.peer = peer
        peer.setMuted(isSilent)
        picture = peer.picture
        let events = peer.events
        peerTask = Task { [weak self] in
            for await event in events {
                guard let self, self.connectionId == id else { return }
                await self.handle(event)
            }
        }
        let frames = peer.frames
        frameTask = Task { [weak self] in
            for await image in frames {
                guard let self, self.connectionId == id else { return }
                self.liveFrame = image
            }
        }
        do {
            let sdp = try await peer.makeOffer()
            guard connectionId == id else { return }
            try await source.offer(RemotePreviewOfferParams(
                projectId: projectId, connectionId: id, sdp: sdp, iceServers: servers,
                relayOnly: relayOnly ? true : nil))
            guard connectionId == id else { return }
            offerAccepted = true
            let waiting = localCandidates
            localCandidates = []
            for candidate in waiting { await send(candidate, connectionId: id) }
            sendQualityIfNeeded()
        } catch is CancellationError {
        } catch {
            guard connectionId == id else { return }
            fail(Self.message(error))
        }
    }

    private func handle(_ event: PreviewPeerEvent) async {
        guard let id = connectionId else { return }
        switch event {
        case .candidate(let line, let mid):
            let candidate = PreviewCandidate(candidate: line, sdpMid: mid)
            if offerAccepted {
                await send(candidate, connectionId: id)
            } else {
                localCandidates.append(candidate)
            }
        case .state(let state):
            switch state {
            case .connected:
                failures = 0
                turnNeeded = false
                stream = .live
            case .failed:
                turnNeeded = true
                fail(String(localized: "Can’t reach the desktop’s picture."))
            case .new, .connecting, .disconnected, .closed:
                break
            }
        }
    }

    private func send(_ candidate: PreviewCandidate, connectionId id: String) async {
        try? await source.candidate(RemotePreviewCandidateParams(
            projectId: projectId, connectionId: id, candidate: candidate.candidate, sdpMid: candidate.sdpMid))
    }

    /// Shows the failure and offers again after a delay, a few times.
    private func fail(_ message: String) {
        guard stream != .idle else { return }
        closePeer()
        stream = .failed(message)
        guard failures < retryDelays.count else { return }
        let delay = retryDelays[failures]
        failures += 1
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isRunning, case .failed = self.stream else { return }
            // Not a retry still to come: startStream() would cancel this task, and with it its own offer.
            self.retryTask = nil
            await self.startStream()
        }
    }

    private func closePeer() {
        peerTask?.cancel()
        peerTask = nil
        frameTask?.cancel()
        frameTask = nil
        peer?.close()
        peer = nil
        picture = .none
    }

    // MARK: Messages

    static func message(_ error: any Error) -> String {
        if error is RemoteSessionClosedError {
            return String(localized: "The connection to the desktop dropped.")
        }
        if error is RemoteNotConnectedError {
            return String(localized: "Not connected to the desktop.")
        }
        return switch (error as? RemoteRPCError)?.code {
        case AgentActionError.projectNotLoaded?:
            String(localized: "The project isn’t open on the desktop. Go back and open it again.")
        case RemoteErrorCodes.methodNotFound?, RemoteErrorCodes.capabilityNotNegotiated?:
            String(localized: "Update Beutl on the desktop to see the preview here.")
        default:
            (error as? RemoteRPCError)?.message ?? error.localizedDescription
        }
    }

    static func streamError(_ reason: String?) -> String {
        switch reason {
        case "negotiation-failed": String(localized: "The desktop couldn’t start the stream.")
        case "encoding-failed": String(localized: "The desktop couldn’t encode the picture.")
        case "hdr-unavailable": String(localized: "The desktop can’t stream HDR.")
        default: String(localized: "The stream from the desktop stopped.")
        }
    }
}

/// An ICE candidate line and its media stream ID.
struct PreviewCandidate: Equatable, Sendable {
    let candidate: String
    let sdpMid: String?
}
