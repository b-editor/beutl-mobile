import Foundation
import Observation

/// The state behind the preview screen: the phone's playback of a project on the desktop and the WebRTC stream that
/// shows it.
///
/// ``run()`` fetches the playback, offers a stream and follows the desktop's notifications until its task is
/// cancelled, which closes the stream (`preview/close`). Signaling follows b-editor/beutl
/// `docs/remote-control/README.md`, "Playback": the offer goes out with a new connection ID, the phone's ICE candidates
/// follow once the desktop has taken the offer, and the desktop's answer and candidates arrive as `preview/signal`
/// tagged with that ID; signals for an older attempt are dropped. A failed stream is offered again after a delay.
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
    /// Why the last playback action failed, until the next one.
    private(set) var actionError: String?
    /// The position the scrubber is dragged to, while it is.
    private(set) var scrubPosition: Double?
    /// The current stream attempt's ID (`preview/offer`).
    private(set) var connectionId: String?

    @ObservationIgnored private let clock: @MainActor () -> TimeInterval
    @ObservationIgnored private let iceServers: [RemoteIceServer]
    @ObservationIgnored private let retryDelays: [Duration]
    @ObservationIgnored private let makeConnectionId: @MainActor () -> String
    @ObservationIgnored private var peer: (any PreviewPeer)?
    @ObservationIgnored private var peerTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// The Try Again button's attempt.
    @ObservationIgnored private var tryAgainTask: Task<Void, Never>?
    /// The task that sends the seeks, one at a time.
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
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

    init(
        projectId: String, source: any PreviewSource, iceServers: [RemoteIceServer] = PreviewIceServers.standard,
        retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)],
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        makeConnectionId: @escaping @MainActor () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.projectId = projectId
        self.source = source
        self.iceServers = iceServers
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
    /// stream.
    func run() async {
        guard !isRunning else { return }
        isRunning = true
        let events = await source.events(projectId: projectId)
        await load()
        if playback != nil { await startStream() }
        for await event in events {
            await handle(event)
        }
        isRunning = false
        tryAgainTask?.cancel()
        tryAgainTask = nil
        seekTask?.cancel()
        pendingSeek = nil
        // The task is cancelled: leave, outside the cancelled task so the request goes out.
        let hadStream = connectionId != nil
        closePeer()
        connectionId = nil
        stream = .idle
        if hadStream {
            let source = source, projectId = projectId
            Task.detached { await source.close(projectId: projectId) }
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
        if playback == nil { await load() }
        // The preview may have closed while the state was on its way.
        guard isRunning, !Task.isCancelled else { return }
        if playback != nil { await startStream() }
    }

    /// Starts ``retry()`` for the Try Again button; leaving the preview cancels it.
    func tryAgain() {
        tryAgainTask?.cancel()
        tryAgainTask = Task { await retry() }
    }

    // MARK: Actions

    func togglePlay() async {
        await act { [projectId, isPlaying] source in
            if isPlaying { return try await source.pause(projectId: projectId) }
            return try await source.play(projectId: projectId)
        }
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

    private func act(_ action: @Sendable (any PreviewSource) async throws -> RemotePlaybackState) async {
        do {
            apply(try await action(source))
            actionError = nil
        } catch is CancellationError {
        } catch {
            actionError = Self.message(error)
        }
    }

    func dismissActionError() {
        actionError = nil
    }

    // MARK: Desktop events

    func handle(_ event: PreviewEvent) async {
        switch event {
        case .changed(let state):
            apply(state)
        case .signal(let signal):
            await handle(signal)
        case .resync:
            // The desktop forgot the playback and its stream.
            await load()
            if playback != nil {
                failures = 0
                await startStream()
            }
        }
    }

    private func apply(_ state: RemotePlaybackState) {
        guard state.projectId == projectId else { return }
        if let playback, state.scene != playback.scene { pendingSeek = nil }
        playback = state
        playbackReceivedAt = clock()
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
            if signal.state == "failed" { fail(String(localized: "The stream from the desktop stopped.")) }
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
        hasAnswer = false
        localCandidates = []
        remoteCandidates = []
        stream = .connecting
        let peer = source.makePeer(projectId: projectId, iceServers: iceServers)
        self.peer = peer
        picture = peer.picture
        let events = peer.events
        peerTask = Task { [weak self] in
            for await event in events {
                guard let self, self.connectionId == id else { return }
                await self.handle(event)
            }
        }
        do {
            let sdp = try await peer.makeOffer()
            guard connectionId == id else { return }
            try await source.offer(RemotePreviewOfferParams(
                projectId: projectId, connectionId: id, sdp: sdp, iceServers: iceServers))
            guard connectionId == id else { return }
            offerAccepted = true
            let waiting = localCandidates
            localCandidates = []
            for candidate in waiting { await send(candidate, connectionId: id) }
            // Another screen may have asked for the blurred backdrop's quality.
            try? await source.setQuality(projectId: projectId, mode: .full)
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
                stream = .live
            case .failed:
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
