import Foundation
import Testing
import UIKit
@testable import BeutlMobile

/// A phone's end of a stream that the test drives: it records what the model gives it and emits what the test says.
@MainActor
final class TestPeer: PreviewPeer {
    let number: Int
    let iceServers: [RemoteIceServer]
    let relayOnly: Bool
    let events: AsyncStream<PreviewPeerEvent>
    private let continuation: AsyncStream<PreviewPeerEvent>.Continuation
    let frames: AsyncStream<UIImage>
    private let frameContinuation: AsyncStream<UIImage>.Continuation
    var picture: PreviewPicture { .none }
    private(set) var answers: [String] = []
    private(set) var candidates: [PreviewCandidate] = []
    private(set) var isMuted = false
    private(set) var isClosed = false

    init(number: Int, iceServers: [RemoteIceServer] = PreviewIceServers.standard, relayOnly: Bool = false) {
        self.number = number
        self.iceServers = iceServers
        self.relayOnly = relayOnly
        (events, continuation) = AsyncStream.makeStream(of: PreviewPeerEvent.self)
        (frames, frameContinuation) = AsyncStream.makeStream(of: UIImage.self)
    }

    func makeOffer() async throws -> String { "offer-\(number)" }
    func setAnswer(_ sdp: String) async throws { answers.append(sdp) }
    func addCandidate(_ candidate: String, sdpMid: String?) async throws {
        candidates.append(PreviewCandidate(candidate: candidate, sdpMid: sdpMid))
    }

    func setMuted(_ isMuted: Bool) { self.isMuted = isMuted }

    func close() {
        isClosed = true
        continuation.finish()
        frameContinuation.finish()
    }

    func emit(_ event: PreviewPeerEvent) { continuation.yield(event) }

    func emit(frame: UIImage) { frameContinuation.yield(frame) }
}

/// The peers a ``StubPreviewSource`` made, in order.
@MainActor
final class TestPeers {
    private(set) var all: [TestPeer] = []
    var last: TestPeer? { all.last }

    func make(iceServers: [RemoteIceServer], relayOnly: Bool) -> TestPeer {
        let peer = TestPeer(number: all.count + 1, iceServers: iceServers, relayOnly: relayOnly)
        all.append(peer)
        return peer
    }
}

/// A desktop's playback methods that record each call and answer with ``state``; the test sends the notifications.
actor StubPreviewSource: PreviewSource {
    enum Call: Equatable, Sendable {
        case state(scene: String?)
        case play, pause
        case seek(Double)
        case step(Int)
        case setResolution(RemotePlaybackResolution)
        case offer(RemotePreviewOfferParams)
        case candidate(RemotePreviewCandidateParams)
        case setQuality(RemotePreviewQuality)
        case close
        case subscribeTimeline(scene: String?)
        case unsubscribeTimeline
    }

    nonisolated let peers: TestPeers
    private(set) var calls: [Call] = []
    var state: RemotePlaybackState
    /// Thrown by the next `playback/state` calls, in order.
    var stateErrors: [any Error] = []
    /// Thrown by the next `playback/play` calls, in order.
    var playErrors: [any Error] = []
    /// Thrown by the next `playback/pause` calls, in order.
    var pauseErrors: [any Error] = []
    /// Thrown by the next `preview/setQuality` calls, in order.
    var qualityErrors: [any Error] = []
    /// False for a desktop older than `reduced`, which then never gets a request for it.
    private var hasReducedQuality = true
    /// Thrown by the next `timeline/subscribe` calls, in order.
    var timelineErrors: [any Error] = []
    /// The TURN configuration for the next relayed attempts; standard STUN when nil.
    private var turnServers: [RemoteIceServer]?
    /// Thrown by the next TURN configuration requests, in order.
    var turnErrors: [any Error] = []
    private(set) var turnRequests = 0
    /// Methods whose answers wait for ``release(_:)``.
    private var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var continuation: AsyncStream<PreviewEvent>.Continuation?

    @MainActor init(state: RemotePlaybackState = StubPreviewSource.sample()) {
        self.state = state
        peers = TestPeers()
    }

    static func sample(isPlaying: Bool = false, position: Double = 0) -> RemotePlaybackState {
        RemotePlaybackState(
            projectId: "p", scene: "Main.scene", isPlaying: isPlaying, position: position, duration: 10,
            frameRate: "30/1", resolution: .full,
            resolutions: [
                RemotePlaybackResolutionChoice(resolution: .full, width: 1920, height: 1080),
                RemotePlaybackResolutionChoice(resolution: .half, width: 960, height: 540),
            ],
            quality: .full, isStreaming: false)
    }

    func hold(_ method: String) { held.insert(method) }

    func release(_ method: String) {
        held.remove(method)
        for waiter in waiting.removeValue(forKey: method) ?? [] { waiter.resume() }
    }

    /// Whether a call of a held method still waits.
    func isWaiting(_ method: String) -> Bool { waiting[method] != nil }

    func setStateErrors(_ errors: [any Error]) { stateErrors = errors }

    func setPlayErrors(_ errors: [any Error]) { playErrors = errors }

    func setPauseErrors(_ errors: [any Error]) { pauseErrors = errors }

    func setQualityErrors(_ errors: [any Error]) { qualityErrors = errors }

    func setHasReducedQuality(_ has: Bool) { hasReducedQuality = has }

    func setTimelineErrors(_ errors: [any Error]) { timelineErrors = errors }

    func setTurnServers(_ servers: [RemoteIceServer]?) { turnServers = servers }

    func setTurnErrors(_ errors: [any Error]) { turnErrors = errors }

    /// An overview of a scene with two tracks.
    static func overview(scene: String = "Main.scene", elementCount: Int? = nil, title: String = "Title")
        -> RemoteTimelineOverview
    {
        let tracks = [
            RemoteTimelineTrack(index: 0, name: "Titles", elements: [
                RemoteTimelineElement(id: "t1", name: title, start: 1, length: 2, kind: .text, color: "#F59E0B",
                                      isEnabled: true),
            ]),
            RemoteTimelineTrack(index: 2, name: "Footage", elements: [
                RemoteTimelineElement(id: "v1", name: "A.mp4", start: -1, length: 5, kind: .video, color: "#2563EB",
                                      isEnabled: true),
                RemoteTimelineElement(id: "v2", name: "B.mp4", start: 4, length: 6, kind: .video, color: "#2563EB",
                                      isEnabled: false),
            ]),
        ]
        return RemoteTimelineOverview(
            projectId: "p", scene: scene, duration: 10, frameRate: "30/1", tracks: tracks,
            elementCount: elementCount ?? 3, isTruncated: (elementCount ?? 3) > 3)
    }

    func send(_ event: PreviewEvent) { continuation?.yield(event) }

    var isWatching: Bool { continuation != nil }

    private func record(_ call: Call, method: String) async {
        calls.append(call)
        if held.contains(method) {
            await withCheckedContinuation { waiting[method, default: []].append($0) }
        }
    }

    func state(projectId: String, scene: String?) async throws -> RemotePlaybackState {
        await record(.state(scene: scene), method: RemotePlaybackMethods.state)
        if !stateErrors.isEmpty { throw stateErrors.removeFirst() }
        if let scene { state.scene = scene }
        return state
    }

    func play(projectId: String) async throws -> RemotePlaybackState {
        await record(.play, method: RemotePlaybackMethods.play)
        if !playErrors.isEmpty { throw playErrors.removeFirst() }
        state.isPlaying = true
        return state
    }

    func pause(projectId: String) async throws -> RemotePlaybackState {
        await record(.pause, method: RemotePlaybackMethods.pause)
        if !pauseErrors.isEmpty { throw pauseErrors.removeFirst() }
        state.isPlaying = false
        return state
    }

    func seek(projectId: String, time: Double) async throws -> RemotePlaybackState {
        await record(.seek(time), method: RemotePlaybackMethods.seek)
        state.position = time
        return state
    }

    func step(projectId: String, frames: Int) async throws -> RemotePlaybackState {
        await record(.step(frames), method: RemotePlaybackMethods.step)
        state.isPlaying = false
        state.position += Double(frames) / 30
        return state
    }

    func setResolution(projectId: String, resolution: RemotePlaybackResolution) async throws -> RemotePlaybackState {
        await record(.setResolution(resolution), method: RemotePlaybackMethods.setResolution)
        state.resolution = resolution
        return state
    }

    func offer(_ params: RemotePreviewOfferParams) async throws {
        // As RemoteSession does: a cancelled task's request never goes out.
        try Task.checkCancellation()
        await record(.offer(params), method: RemotePlaybackMethods.offer)
    }

    func candidate(_ params: RemotePreviewCandidateParams) async throws {
        await record(.candidate(params), method: RemotePlaybackMethods.candidate)
    }

    func setQuality(projectId: String, mode: RemotePreviewQuality) async throws {
        guard mode != .reduced || hasReducedQuality else { throw RemoteReducedQualityUnsupportedError() }
        // As RemoteSession does: cancelling the task ends the wait for the answer.
        await withTaskCancellationHandler {
            await record(.setQuality(mode), method: RemotePlaybackMethods.setQuality)
        } onCancel: {
            Task { await self.release(RemotePlaybackMethods.setQuality) }
        }
        try Task.checkCancellation()
        if !qualityErrors.isEmpty { throw qualityErrors.removeFirst() }
    }

    func close(projectId: String) async {
        await record(.close, method: RemotePlaybackMethods.close)
    }

    func subscribeTimeline(projectId: String, scene: String?) async throws -> RemoteTimelineOverview {
        await record(.subscribeTimeline(scene: scene), method: RemoteTimelineMethods.subscribe)
        if !timelineErrors.isEmpty { throw timelineErrors.removeFirst() }
        return Self.overview(scene: scene ?? state.scene)
    }

    func unsubscribeTimeline(projectId: String) async {
        await record(.unsubscribeTimeline, method: RemoteTimelineMethods.unsubscribe)
    }

    func turnIceServers() async throws -> [RemoteIceServer] {
        turnRequests += 1
        if !turnErrors.isEmpty { throw turnErrors.removeFirst() }
        return turnServers ?? PreviewIceServers.standard
    }

    var timelineCalls: [Call] {
        calls.filter {
            switch $0 {
            case .subscribeTimeline, .unsubscribeTimeline: true
            default: false
            }
        }
    }

    func events(projectId: String) async -> AsyncStream<PreviewEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: PreviewEvent.self)
        self.continuation = continuation
        return stream
    }

    @MainActor func makePeer(projectId: String, iceServers: [RemoteIceServer], relayOnly: Bool) -> any PreviewPeer {
        peers.make(iceServers: iceServers, relayOnly: relayOnly)
    }

    var offers: [RemotePreviewOfferParams] {
        calls.compactMap { if case .offer(let offer) = $0 { offer } else { nil } }
    }

    var sentCandidates: [RemotePreviewCandidateParams] {
        calls.compactMap { if case .candidate(let candidate) = $0 { candidate } else { nil } }
    }
}

/// The preview's signaling and playback state, over a source and a peer the tests drive.
@MainActor
@Suite(.timeLimit(.minutes(4)))
struct PreviewModelTests {
    let source = StubPreviewSource()
    /// The model's clock, moved by hand.
    final class Clock { var now: TimeInterval = 100 }
    let clock = Clock()
    let settings = PreviewSettings(defaults: UserDefaults(suiteName: "PreviewModelTests.\(UUID().uuidString)")!)

    private func makeModel(retryDelays: [Duration] = [.milliseconds(1)]) -> PreviewModel {
        var count = 0
        let clock = clock
        return PreviewModel(
            projectId: "p", source: source, settings: settings, retryDelays: retryDelays, clock: { clock.now },
            makeConnectionId: {
                count += 1
                return "c\(count)"
            })
    }

    private func qualities() async -> [RemotePreviewQuality] {
        await source.calls.compactMap {
            if case .setQuality(let quality) = $0 { quality } else { nil }
        }
    }

    /// The play, pause and quality requests, in the order they went out.
    private func playbackCalls() async -> [StubPreviewSource.Call] {
        await source.calls.filter {
            switch $0 {
            case .play, .pause, .setQuality: true
            default: false
            }
        }
    }

    private func waitUntil(_ what: String = "condition", _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<pollBudget {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TimedOut(description: "Timed out waiting for \(what).")
    }

    private func signal(_ type: RemotePreviewSignalType, _ connection: String?, sdp: String? = nil,
                        candidate: String? = nil, state: String? = nil, message: String? = nil) -> PreviewEvent
    {
        .signal(RemotePreviewSignal(
            projectId: "p", type: type, connectionId: connection, sdp: sdp, candidate: candidate, sdpMid: "0",
            state: state, message: message))
    }

    /// Runs the model until its first offer is out.
    private func start(_ model: PreviewModel) async throws -> Task<Void, Never> {
        let task = Task { await model.run() }
        try await waitUntil("the offer") { await source.offers.count == 1 }
        try await waitUntil("the events") { await source.isWatching }
        return task
    }

    // MARK: Signaling

    @Test func offersAfterTheStateAndSendsCandidatesOnlyOnceTheDesktopTookTheOffer() async throws {
        await source.hold(RemotePlaybackMethods.offer)
        let model = makeModel()
        let task = Task { await model.run() }
        defer { task.cancel() }
        try await waitUntil("the offer") { await source.offers.count == 1 }

        // Gathered while the offer is out: a candidate before the offer would belong to nothing on the desktop.
        source.peers.last?.emit(.candidate("candidate:1 1 udp 1 10.0.0.2 5000 typ host", sdpMid: "0"))
        try await Task.sleep(for: .milliseconds(30))
        #expect(await source.sentCandidates.isEmpty)

        await source.release(RemotePlaybackMethods.offer)
        try await waitUntil("the candidate") { await source.sentCandidates.count == 1 }
        let calls = await source.calls
        #expect(calls.first == .state(scene: nil))
        let offer = try #require(await source.offers.first)
        #expect(offer == RemotePreviewOfferParams(
            projectId: "p", connectionId: "c1", sdp: "offer-1", iceServers: PreviewIceServers.standard))
        #expect(await source.sentCandidates == [RemotePreviewCandidateParams(
            projectId: "p", connectionId: "c1", candidate: "candidate:1 1 udp 1 10.0.0.2 5000 typ host", sdpMid: "0")])
        try await waitUntil("full quality") { await source.calls.contains(.setQuality(.full)) }
        #expect(model.stream == .connecting)

        source.peers.last?.emit(.state(.connected))
        try await waitUntil("live") { model.stream == .live }
    }

    @Test func addsTheDesktopsCandidatesOnlyAfterItsAnswer() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        let peer = try #require(source.peers.last)

        await source.send(signal(.candidate, "c1", candidate: "candidate:2"))
        try await Task.sleep(for: .milliseconds(30))
        #expect(peer.candidates.isEmpty)

        await source.send(signal(.answer, "c1", sdp: "answer-1"))
        try await waitUntil("the answer") { peer.answers == ["answer-1"] }
        try await waitUntil("the early candidate") { peer.candidates.map(\.candidate) == ["candidate:2"] }
        await source.send(signal(.candidate, "c1", candidate: "candidate:3"))
        try await waitUntil("the late candidate") { peer.candidates.count == 2 }
        #expect(peer.candidates.last == PreviewCandidate(candidate: "candidate:3", sdpMid: "0"))
    }

    @Test func dropsSignalsForAnOlderAttempt() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        let peer = try #require(source.peers.last)

        await source.send(signal(.answer, "c0", sdp: "stale"))
        await source.send(signal(.error, "c0", message: "negotiation-failed"))
        await source.send(signal(.answer, "c1", sdp: "fresh"))
        try await waitUntil("the answer") { peer.answers == ["fresh"] }
        #expect(model.stream == .connecting)
    }

    @Test func offersAgainWithANewConnectionWhenTheStreamFails() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        let first = try #require(source.peers.last)

        first.emit(.state(.failed))
        try await waitUntil("a new offer") { await source.offers.count == 2 }
        #expect(first.isClosed)
        #expect(await source.offers.map(\.connectionId) == ["c1", "c2"])
        #expect(await source.offers.last?.sdp == "offer-2")
        #expect(model.connectionId == "c2")
    }

    @Test func aConnectionFailureRetriesThroughTurnWithRelayOnly() async throws {
        let turn = [
            RemoteIceServer(urls: ["turn:relay.example:3478"], username: "temporary", credential: "secret"),
            RemoteIceServer(urls: ["stun:stun.example:3478"]),
        ]
        await source.setTurnServers(turn)
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        let first = try #require(source.peers.all.first)
        #expect(first.iceServers == PreviewIceServers.standard)
        #expect(first.relayOnly == false)
        let firstOffer = try #require(await source.offers.first)
        #expect(firstOffer.iceServers == PreviewIceServers.standard)
        #expect(firstOffer.relayOnly == nil)

        first.emit(.state(.failed))
        try await waitUntil("the relay offer") { await source.offers.count == 2 }
        let second = try #require(source.peers.last)
        #expect(await source.turnRequests == 1)
        #expect(second.iceServers == turn)
        #expect(second.relayOnly == true)
        let relayOffer = try #require(await source.offers.last)
        #expect(relayOffer.connectionId == "c2")
        #expect(relayOffer.iceServers == turn)
        #expect(relayOffer.relayOnly == true)
    }

    @Test func aTurnConfigurationFailureFallsBackToStunAndTriesTurnAgain() async throws {
        let turn = [RemoteIceServer(urls: ["turn:relay.example:3478"], username: "u", credential: "p")]
        await source.setTurnServers(turn)
        await source.setTurnErrors([RemoteRPCError(code: RemoteErrorCodes.internalError, message: "TURN")])
        let model = makeModel(retryDelays: [.milliseconds(1), .milliseconds(1)])
        let task = try await start(model)
        defer { task.cancel() }

        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the fallback offer") { await source.offers.count == 2 }
        #expect(await source.turnRequests == 1)
        #expect(source.peers.last?.iceServers == PreviewIceServers.standard)
        #expect(source.peers.last?.relayOnly == false)
        #expect(await source.offers.last?.relayOnly == nil)

        await source.setTurnErrors([])
        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the relay offer") { await source.offers.count == 3 }
        #expect(await source.turnRequests == 2)
        #expect(source.peers.last?.iceServers == turn)
        #expect(source.peers.last?.relayOnly == true)
        #expect(await source.offers.last?.iceServers == turn)
    }

    @Test func stunOnlyTurnResultsKeepStunAndDirectMode() async throws {
        await source.setTurnServers(PreviewIceServers.standard)
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the retry's offer") { await source.offers.count == 2 }
        #expect(await source.turnRequests == 1)
        #expect(source.peers.last?.iceServers == PreviewIceServers.standard)
        #expect(source.peers.last?.relayOnly == false)
        #expect(await source.offers.last?.iceServers == PreviewIceServers.standard)
        #expect(await source.offers.last?.relayOnly == nil)
    }

    @Test func anEncodingFailureAfterTurnConsumesThePreferenceAndRetriesWithStun() async throws {
        let turn = [RemoteIceServer(urls: ["turn:relay.example:3478"], username: "u", credential: "p")]
        await source.setTurnServers(turn)
        let model = makeModel(retryDelays: [.milliseconds(1), .milliseconds(1)])
        let task = try await start(model)
        defer { task.cancel() }

        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the relay offer") { await source.offers.count == 2 }
        #expect(await source.offers.last?.relayOnly == true)

        await source.send(signal(.error, "c2", message: "encoding-failed"))
        try await waitUntil("the STUN retry") { await source.offers.count == 3 }
        #expect(await source.turnRequests == 1)
        #expect(source.peers.last?.iceServers == PreviewIceServers.standard)
        #expect(source.peers.last?.relayOnly == false)
        #expect(await source.offers.last?.relayOnly == nil)
    }

    @Test func aDesktopSignalingFailureRetriesWithoutAskingForTurn() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        await source.send(signal(.error, "c1", message: "encoding-failed"))
        try await waitUntil("the retry's offer") { await source.offers.count == 2 }
        #expect(await source.turnRequests == 0)
        #expect(await source.offers.last?.relayOnly == nil)
        #expect(source.peers.last?.relayOnly == false)
    }

    @Test func anAutomaticRetryOffersAndCanRetryAgain() async throws {
        let model = makeModel(retryDelays: [.milliseconds(1), .milliseconds(1)])
        let task = try await start(model)
        defer { task.cancel() }

        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the retry's offer") { await source.offers.count == 2 }
        try await waitUntil("full quality") { await source.calls.contains(.setQuality(.full)) }
        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the second retry's offer") { await source.offers.count == 3 }
        #expect(await source.offers.map(\.connectionId) == ["c1", "c2", "c3"])
    }

    @Test func aNewOfferAsksAgainForTheQualityNeededNow() async throws {
        let model = makeModel()
        model.isMetered = true
        model.agentWorks = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("background quality") { await self.qualities() == [.background] }

        // The agent finished while the stream ran.
        model.agentWorks = false
        try await waitUntil("the reduced quality") { await self.qualities() == [.background, .reduced] }

        // A reconnect is a new desktop-side stream: it is asked again for what is shown now.
        source.peers.last?.emit(.state(.failed))
        try await waitUntil("a new offer") { await source.offers.count == 2 }
        try await waitUntil("the quality after the new offer") {
            await self.qualities().count == 3
        }
        #expect(await self.qualities() == [.background, .reduced, .reduced])
    }

    @Test func sendsTheQualityThatWasAskedForWhileTheOfferWasOutAndSkipsRepeats() async throws {
        await source.hold(RemotePlaybackMethods.offer)
        settings.dataUse = .saving
        let model = makeModel()
        let task = Task { await model.run() }
        defer { task.cancel() }
        try await waitUntil("the offer") { await source.offers.count == 1 }

        // Chosen before the desktop takes the offer: only the latest quality goes out.
        model.setDataUse(.full)
        await source.release(RemotePlaybackMethods.offer)
        try await waitUntil("full quality") { await self.qualities() == [.full] }
        #expect(await self.qualities() == [.full])

        model.setDataUse(.saving)
        try await waitUntil("the reduced quality") { await self.qualities() == [.full, .reduced] }
        // Automatic saves data on this network as well.
        model.isMetered = true
        model.setDataUse(.automatic)
        try await Task.sleep(for: .milliseconds(30))
        #expect(await self.qualities() == [.full, .reduced])

        model.isMetered = false
        try await waitUntil("full quality again") { await self.qualities() == [.full, .reduced, .full] }
        #expect(model.requestedQuality == .full)
    }

    @Test(arguments: [
        // On a mobile network, and less still while only the agent changes the picture.
        (.automatic, isMetered: true, agentWorks: false, isPlaying: true, .reduced),
        (.automatic, isMetered: true, agentWorks: false, isPlaying: false, .reduced),
        (.automatic, isMetered: true, agentWorks: true, isPlaying: true, .reduced),
        (.automatic, isMetered: true, agentWorks: true, isPlaying: false, .background),
        (.automatic, isMetered: false, agentWorks: false, isPlaying: true, .full),
        (.automatic, isMetered: false, agentWorks: true, isPlaying: false, .full),
        (.full, isMetered: true, agentWorks: false, isPlaying: true, .full),
        (.full, isMetered: true, agentWorks: true, isPlaying: false, .full),
        // On every network.
        (.saving, isMetered: false, agentWorks: false, isPlaying: true, .reduced),
        (.saving, isMetered: false, agentWorks: false, isPlaying: false, .reduced),
        (.saving, isMetered: false, agentWorks: true, isPlaying: false, .background),
    ] as [(PreviewDataUse, isMetered: Bool, agentWorks: Bool, isPlaying: Bool, RemotePreviewQuality)])
    func picksTheQuality(
        use: PreviewDataUse, isMetered: Bool, agentWorks: Bool, isPlaying: Bool, expected: RemotePreviewQuality
    ) {
        #expect(use.quality(isMetered: isMetered, agentWorks: agentWorks, isPlaying: isPlaying, hasReduced: true)
            == expected)
    }

    @Test(arguments: [
        (.automatic, isMetered: true, agentWorks: false, isPlaying: true, .full),
        (.automatic, isMetered: true, agentWorks: true, isPlaying: false, .background),
        (.full, isMetered: true, agentWorks: false, isPlaying: true, .full),
        (.saving, isMetered: false, agentWorks: false, isPlaying: true, .background),
    ] as [(PreviewDataUse, isMetered: Bool, agentWorks: Bool, isPlaying: Bool, RemotePreviewQuality)])
    func picksTheQualityOfAnOlderDesktop(
        use: PreviewDataUse, isMetered: Bool, agentWorks: Bool, isPlaying: Bool, expected: RemotePreviewQuality
    ) {
        #expect(use.quality(isMetered: isMetered, agentWorks: agentWorks, isPlaying: isPlaying, hasReduced: false)
            == expected)
    }

    @Test func playingRaisesTheQualityBeforeTheSceneStartsAndPausingLowersItAgain() async throws {
        let model = makeModel()
        model.isMetered = true
        model.agentWorks = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("background quality") { await self.qualities() == [.background] }

        await model.togglePlay()
        #expect(await playbackCalls() == [.setQuality(.background), .setQuality(.reduced), .play])

        await model.togglePlay()
        try await waitUntil("background quality again") { await self.qualities().count == 3 }
        #expect(await playbackCalls().suffix(2) == [.pause, .setQuality(.background)])

        // The scene's end pauses it on the desktop.
        await model.togglePlay()
        await source.send(.changed(StubPreviewSource.sample(position: 9.9)))
        try await waitUntil("background quality at the end") { await self.qualities().count == 5 }
        #expect(await qualities().last == .background)
    }

    @Test func playingWaitsForALowerQualityStillOnItsWay() async throws {
        let model = makeModel()
        model.isMetered = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("the reduced quality") { await self.qualities() == [.reduced] }
        await source.hold(RemotePlaybackMethods.setQuality)
        model.agentWorks = true
        try await waitUntil("the lower quality's request") { await self.qualities() == [.reduced, .background] }

        // The desktop's last answer was for the quality with sound, which it is about to leave.
        let playing = Task { await model.togglePlay() }
        try await Task.sleep(for: .milliseconds(20))
        await source.release(RemotePlaybackMethods.setQuality)
        await playing.value
        #expect(await playbackCalls()
            == [.setQuality(.reduced), .setQuality(.background), .setQuality(.reduced), .play])
    }

    @Test func playingStartsNothingWhileTheQualityCannotBeRaised() async throws {
        let model = makeModel()
        model.isMetered = true
        model.agentWorks = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("background quality") { await self.qualities() == [.background] }

        // The connection was gone for too long: the desktop would play without sound.
        let late = RemoteRequestTimeoutError(method: RemotePlaybackMethods.setQuality)
        await source.setQualityErrors([late])
        await model.togglePlay()
        #expect(model.actionError == late.errorDescription)
        try await waitUntil("background quality again") {
            await self.qualities() == [.background, .reduced, .background]
        }
        #expect(await !playbackCalls().contains(.play))

        await model.togglePlay()
        #expect(model.actionError == nil)
        #expect(await playbackCalls().suffix(2) == [.setQuality(.reduced), .play])
    }

    @Test func leavingDropsAQualityRequestStillOnItsWay() async throws {
        let model = makeModel()
        model.isMetered = true
        let task = try await start(model)
        try await waitUntil("the reduced quality") { await self.qualities() == [.reduced] }
        await source.hold(RemotePlaybackMethods.setQuality)
        model.agentWorks = true
        try await waitUntil("the lower quality's request") { await source.isWaiting(RemotePlaybackMethods.setQuality) }

        // It would change the next stream of the project once the connection is back.
        task.cancel()
        await task.value
        #expect(await !source.isWaiting(RemotePlaybackMethods.setQuality))
        #expect(await source.calls.last == .close)
    }

    @Test func aRefusedPlayLowersTheQualityAgain() async throws {
        await source.setPlayErrors([RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "No.")])
        let model = makeModel()
        model.isMetered = true
        model.agentWorks = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("background quality") { await self.qualities() == [.background] }

        await model.togglePlay()
        #expect(model.actionError == "No.")
        try await waitUntil("background quality again") {
            await self.qualities() == [.background, .reduced, .background]
        }
    }

    @Test func leavingWiFiWhilePlayingSavesDataWithoutStoppingTheScene() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("full quality") { await self.qualities() == [.full] }
        await model.togglePlay()

        model.isMetered = true
        try await waitUntil("the reduced quality") { await self.qualities() == [.full, .reduced] }
        #expect(await playbackCalls() == [.setQuality(.full), .play, .setQuality(.reduced)])
        #expect(model.isPlaying)
    }

    @Test func pausingAndPlayingOnAMobileNetworkKeepOneQuality() async throws {
        let model = makeModel()
        model.isMetered = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("the reduced quality") { await self.qualities() == [.reduced] }

        // Playing need not wait for a switch, and dragging the playhead in between saves data too.
        await model.togglePlay()
        await model.togglePlay()
        await model.togglePlay()
        try await Task.sleep(for: .milliseconds(30))
        #expect(await playbackCalls() == [.setQuality(.reduced), .play, .pause, .play])
    }

    // MARK: Desktops without the reduced quality

    @Test func anOlderDesktopPlaysAtFullQualityOnAMobileNetwork() async throws {
        await source.setHasReducedQuality(false)
        let model = makeModel()
        model.isMetered = true
        model.agentWorks = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("background quality") { await self.qualities() == [.background] }

        // The phone finds out only now, and the scene still waits for the quality with sound.
        await model.togglePlay()
        #expect(await playbackCalls() == [.setQuality(.background), .setQuality(.full), .play])
        #expect(model.actionError == nil)
        #expect(!model.isSilent)
    }

    @Test func anOlderDesktopSavesDataWithoutTheSound() async throws {
        await source.setHasReducedQuality(false)
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("full quality") { await self.qualities() == [.full] }

        // The button shows no sound at once, also while the desktop still sends it.
        await source.hold(RemotePlaybackMethods.setQuality)
        model.setDataUse(.saving)
        try await waitUntil("background quality") { await self.qualities() == [.full, .background] }
        #expect(model.lacksSound)
        #expect(model.isSilent)
        #expect(source.peers.last?.isMuted == true)
        await source.release(RemotePlaybackMethods.setQuality)

        await model.togglePlay()
        #expect(await playbackCalls() == [.setQuality(.full), .setQuality(.background), .play])

        model.setDataUse(.full)
        #expect(!model.isSilent)
        #expect(source.peers.last?.isMuted == false)
    }

    @Test func anUpdatedDesktopIsAskedForTheReducedQualityAgain() async throws {
        await source.setHasReducedQuality(false)
        let model = makeModel()
        model.isMetered = true
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("full quality") { await self.qualities() == [.full] }

        // The desktop came back as a newer build.
        await source.setHasReducedQuality(true)
        await source.send(.resync)
        try await waitUntil("the reduced quality") { await self.qualities() == [.full, .reduced] }
        #expect(model.hasReducedQuality)
    }

    // MARK: Sound

    @Test func mutesTheStreamAndEveryOneAfterIt() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        #expect(source.peers.last?.isMuted == false)

        model.setMuted(true)
        #expect(source.peers.last?.isMuted == true)

        source.peers.last?.emit(.state(.failed))
        try await waitUntil("a new peer") { source.peers.all.count == 2 }
        #expect(source.peers.last?.isMuted == true)
    }

    @Test func savingDataKeepsTheSound() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        model.setDataUse(.saving)
        try await waitUntil("the reduced quality") { await self.qualities().last == .reduced }
        #expect(!model.lacksSound)
        #expect(!model.isSilent)
        #expect(source.peers.last?.isMuted == false)
    }

    @Test func theNextProjectKeepsTheSoundAndTheDataUse() {
        let first = makeModel()
        #expect(!first.isMuted)
        #expect(first.dataUse == .automatic)
        first.setMuted(true)
        first.setDataUse(.saving)

        let next = makeModel()
        #expect(next.isMuted)
        #expect(next.dataUse == .saving)
    }

    @Test func showsThePeersFramesAsTheBackdropAndDropsThemWhenStopped() async throws {
        let model = makeModel()
        let task = try await start(model)
        let peer = try #require(source.peers.last)
        let frame = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        #expect(model.liveFrame == nil)

        peer.emit(frame: frame)
        try await waitUntil("the live frame") { model.liveFrame != nil }
        #expect(model.liveFrame === frame)

        task.cancel()
        await task.value
        #expect(model.liveFrame == nil)
    }

    @Test func runsAgainAfterStopping() async throws {
        let model = makeModel()
        let first = try await start(model)
        first.cancel()
        await first.value
        try await waitUntil("the close") { await source.calls.last == .close }
        #expect(model.stream == .idle)

        let second = Task { await model.run() }
        defer { second.cancel() }
        try await waitUntil("the new offer") { await source.offers.count == 2 }
        try await waitUntil("live again") { model.stream == .connecting || model.stream == .live }
        #expect(await source.offers.map(\.connectionId) == ["c1", "c2"])
        #expect(model.liveFrame == nil)
    }

    @Test func aNewRunWaitsForThePreviousCleanupToCloseTheStream() async throws {
        let model = makeModel()
        let first = try await start(model)
        await source.hold(RemotePlaybackMethods.close)
        first.cancel()
        try await waitUntil("the cleanup's close") { await source.calls.contains(.close) }

        let second = Task { await model.run() }
        try await Task.sleep(for: .milliseconds(40))
        #expect(await source.offers.count == 1)

        await source.release(RemotePlaybackMethods.close)
        await first.value
        try await waitUntil("the new offer") { await source.offers.count == 2 }
        second.cancel()
        await second.value
    }

    @Test(arguments: [false, true])
    func aLateQualityReplyDoesNotSkipTheNextOffer(isError: Bool) async throws {
        if isError { await source.setQualityErrors([RemoteSessionClosedError(reason: nil)]) }
        let model = makeModel()
        await source.hold(RemotePlaybackMethods.setQuality)
        let task = try await start(model)
        defer { task.cancel() }
        try await waitUntil("the first quality request") { await self.qualities() == [.full] }

        // The peer fails while the first quality request still waits for its reply.
        source.peers.last?.emit(.state(.failed))
        try await waitUntil("the retry's offer") { await source.offers.count == 2 }
        try await Task.sleep(for: .milliseconds(20))
        await source.release(RemotePlaybackMethods.setQuality)
        try await waitUntil("the quality sent to the new stream") { await self.qualities() == [.full, .full] }
    }

    @Test func tryAgainStopsWhenThePreviewClosesBeforeTheStateArrives() async throws {
        await source.setStateErrors([RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "No.")])
        let model = makeModel()
        let task = Task { await model.run() }
        try await waitUntil("the failure") { if case .failed = model.loadState { true } else { false } }
        try await waitUntil("the events") { await source.isWatching }

        await source.hold(RemotePlaybackMethods.state)
        model.tryAgain()
        try await waitUntil("the second state") { await source.calls.count == 2 }
        task.cancel()
        await task.value
        await source.release(RemotePlaybackMethods.state)
        try await Task.sleep(for: .milliseconds(30))
        #expect(await source.offers.isEmpty)
        #expect(source.peers.all.isEmpty)
    }

    @Test func showsTheDesktopsErrorAndStopsRetryingAfterTheLastDelay() async throws {
        let model = makeModel(retryDelays: [])
        let task = try await start(model)
        defer { task.cancel() }

        await source.send(signal(.error, "c1", message: "encoding-failed"))
        try await waitUntil("the failure") { model.stream == .failed(PreviewModel.streamError("encoding-failed")) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await source.offers.count == 1)

        // Retry starts again by hand.
        await model.retry()
        #expect(await source.offers.map(\.connectionId) == ["c1", "c2"])
    }

    @Test func startsOverWhenTheDesktopStartedANewSession() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        // The desktop is still opening the project on the new session.
        await source.setStateErrors([RemoteRPCError(code: AgentActionError.projectNotLoaded, message: "not open")])

        await source.send(.resync)
        try await waitUntil("a new offer") { await source.offers.count == 2 }
        let states = await source.calls.filter { if case .state = $0 { true } else { false } }
        #expect(states.count == 3)
        #expect(model.loadState == .loaded)
    }

    @Test func leavingClosesTheStreamAndThePeer() async throws {
        let model = makeModel()
        let task = try await start(model)
        let peer = try #require(source.peers.last)

        task.cancel()
        try await waitUntil("the close") { await source.calls.last == .close }
        #expect(peer.isClosed)
        #expect(model.stream == .idle)
    }

    // MARK: Playback

    @Test func followsTheDesktopAndMovesAPlayingPlayheadOn() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        #expect(model.position(at: clock.now) == 0)

        clock.now = 200
        await source.send(.changed(StubPreviewSource.sample(isPlaying: true, position: 2)))
        try await waitUntil("playing") { model.isPlaying }
        #expect(abs(model.position(at: 201.5) - 3.5) < 1e-9)
        // It stops at the last frame, where the desktop pauses.
        #expect(abs(model.position(at: 260) - 299.0 / 30) < 1e-9)

        // Another project's state is not this one's.
        var other = StubPreviewSource.sample(isPlaying: false, position: 7)
        other.projectId = "q"
        await source.send(.changed(other))
        await source.send(.changed(StubPreviewSource.sample(isPlaying: false, position: 4)))
        try await waitUntil("paused") { !model.isPlaying }
        #expect(model.position(at: 300) == 4)
    }

    @Test func playsPausesStepsAndChangesTheResolution() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        await model.togglePlay()
        #expect(model.isPlaying)
        await model.togglePlay()
        #expect(!model.isPlaying)
        await model.step(by: 1)
        await model.step(by: -1)
        await model.setResolution(.half)
        await model.setResolution(.half)
        #expect(model.currentResolution == RemotePlaybackResolutionChoice(resolution: .half, width: 960, height: 540))
        let actions = await source.calls.filter {
            switch $0 {
            case .play, .pause, .step, .setResolution: true
            default: false
            }
        }
        #expect(actions == [.play, .pause, .step(1), .step(-1), .setResolution(.half)])
    }

    @Test func annotationCaptureStopsWhenPauseFails() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        let peer = try #require(source.peers.last)
        let frame = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        peer.emit(.state(.connected))
        peer.emit(frame: frame)
        try await waitUntil("live frame") { model.stream == .live && model.liveFrame != nil }
        await source.send(.changed(StubPreviewSource.sample(isPlaying: true, position: 2)))
        try await waitUntil("playing") { model.isPlaying }
        await source.setPauseErrors([RemoteRPCError(code: RemoteErrorCodes.internalError, message: "Pause failed.")])

        let captured = await model.captureFrameForAnnotation()

        #expect(captured == nil)
        #expect(model.isPlaying)
        #expect(model.actionError != nil)
        #expect(model.liveFrame != nil)
    }

    @Test func scrubbingSendsOneSeekAtATimeAndKeepsOnlyTheLatest() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        await source.hold(RemotePlaybackMethods.seek)

        model.scrub(to: 1)
        try await waitUntil("the first seek") { await source.calls.contains(.seek(1)) }
        model.scrub(to: 2)
        model.scrub(to: 3)
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.position(at: clock.now) == 3)

        let end = Task { await model.endScrub() }
        await source.release(RemotePlaybackMethods.seek)
        await end.value
        let seeks = await source.calls.compactMap { if case .seek(let time) = $0 { time } else { nil } }
        #expect(seeks == [1, 3])
        #expect(model.scrubPosition == nil)
        #expect(model.position(at: clock.now) == 3)
    }

    @Test func aNewSceneDropsTheSeekWaitingForTheOneInFlight() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        await source.hold(RemotePlaybackMethods.seek)

        model.scrub(to: 1)
        try await waitUntil("the first seek") { await source.calls.contains(.seek(1)) }
        model.scrub(to: 3)
        try await Task.sleep(for: .milliseconds(20))
        await model.selectScene("Intro.scene")
        await source.release(RemotePlaybackMethods.seek)
        try await Task.sleep(for: .milliseconds(30))
        let seeks = await source.calls.compactMap { if case .seek(let time) = $0 { time } else { nil } }
        #expect(seeks == [1])
    }

    @Test func leavingStopsTheSeeksAndTheWaitForThem() async throws {
        let model = makeModel()
        let task = try await start(model)
        await source.hold(RemotePlaybackMethods.seek)

        model.scrub(to: 1)
        try await waitUntil("the first seek") { await source.calls.contains(.seek(1)) }
        model.scrub(to: 3)
        let end = Task { await model.endScrub() }
        task.cancel()
        await task.value
        end.cancel()
        await end.value
        await source.release(RemotePlaybackMethods.seek)
        try await Task.sleep(for: .milliseconds(30))
        let seeks = await source.calls.compactMap { if case .seek(let time) = $0 { time } else { nil } }
        #expect(seeks == [1])
    }

    @Test func saysWhyAnActionFailed() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        await source.setStateErrors([RemoteRPCError(code: RemoteErrorCodes.invalidParams, message: "No such scene.")])

        await model.selectScene("Other.scene")
        #expect(model.actionError == "No such scene.")
        #expect(model.playback?.scene == "Main.scene")
        await model.selectScene("Other.scene")
        #expect(model.actionError == nil)
        #expect(model.playback?.scene == "Other.scene")
    }
}

/// The timeline overview's subscription, its updates, and what a tap on it seeks to.
@MainActor
@Suite(.timeLimit(.minutes(4)))
struct PreviewTimelineTests {
    let source = StubPreviewSource()

    private func makeModel() -> PreviewModel {
        PreviewModel(projectId: "p", source: source, retryDelays: [.milliseconds(1)])
    }

    private func waitUntil(_ what: String = "condition", _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<pollBudget {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TimedOut(description: "Timed out waiting for \(what).")
    }

    /// Runs the model until it has the timeline and follows the desktop's notifications.
    private func start(_ model: PreviewModel) async throws -> Task<Void, Never> {
        let task = Task { await model.run() }
        try await waitUntil("the timeline") { model.timeline != nil }
        try await waitUntil("the events") { await source.isWatching }
        return task
    }

    @Test func subscribesToThePlayedSceneAndUnsubscribesOnLeaving() async throws {
        let model = makeModel()
        let task = try await start(model)
        #expect(await source.timelineCalls == [.subscribeTimeline(scene: "Main.scene")])
        #expect(model.timeline == StubPreviewSource.overview())

        task.cancel()
        await task.value
        try await waitUntil("the close") { await source.calls.last == .close }
        #expect(await source.timelineCalls == [.subscribeTimeline(scene: "Main.scene"), .unsubscribeTimeline])
    }

    @Test func followsASceneSwitchAndDropsTheOldScenesOverview() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        await model.selectScene("Scenes/Intro.scene")
        #expect(await source.timelineCalls == [
            .subscribeTimeline(scene: "Main.scene"), .subscribeTimeline(scene: "Scenes/Intro.scene"),
        ])
        #expect(model.timeline?.scene == "Scenes/Intro.scene")

        // A change of the scene played before is stale.
        await source.send(.timeline(StubPreviewSource.overview(scene: "Main.scene", title: "Old")))
        // A switch the desktop reports, as from another action, subscribes again too.
        var back = StubPreviewSource.sample()
        back.scene = "Main.scene"
        await source.send(.changed(back))
        try await waitUntil("the switch back") { model.timeline?.scene == "Main.scene" }
        #expect(model.timeline?.tracks.first?.elements.first?.name == "Title")
        #expect(await source.timelineCalls.count == 3)

        // The same scene again asks for nothing.
        await source.send(.changed(back))
        try await Task.sleep(for: .milliseconds(30))
        #expect(await source.timelineCalls.count == 3)
    }

    @Test func takesTheDesktopsChanges() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        // Another project's overview is not this one's.
        var other = StubPreviewSource.overview(title: "Other")
        other.projectId = "q"
        await source.send(.timeline(other))
        await source.send(.timeline(StubPreviewSource.overview(title: "Renamed")))
        try await waitUntil("the change") { model.timeline?.tracks.first?.elements.first?.name == "Renamed" }
    }

    @Test func subscribesAgainAfterANewSession() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }

        await source.send(.resync)
        try await waitUntil("the new subscription") { await source.timelineCalls.count == 2 }
        #expect(await source.timelineCalls == [
            .subscribeTimeline(scene: "Main.scene"), .subscribeTimeline(scene: "Main.scene"),
        ])
    }

    @Test func aDesktopWithoutTheTimelineShowsNoneAndIsNotAskedAgain() async throws {
        await source.setTimelineErrors([RemoteTimelineUnsupportedError()])
        let model = makeModel()
        let task = Task { await model.run() }
        defer { task.cancel() }
        try await waitUntil("the offer") { await source.offers.count == 1 }
        try await waitUntil("the subscription") { await source.timelineCalls.count == 1 }
        try await Task.sleep(for: .milliseconds(20))

        await model.selectScene("Scenes/Intro.scene")
        #expect(model.timeline == nil)
        #expect(model.actionError == nil)
        #expect(await source.timelineCalls.count == 1)
    }

    @Test func aNewSessionAsksAgainForTheTimelineAnUnsupportedOneRefused() async throws {
        await source.setTimelineErrors([RemoteTimelineUnsupportedError()])
        let model = makeModel()
        let task = Task { await model.run() }
        defer { task.cancel() }
        try await waitUntil("the refused subscription") { await source.timelineCalls.count == 1 }
        #expect(model.timeline == nil)

        // The desktop came back as a build that has the timeline.
        await source.send(.resync)
        try await waitUntil("the new subscription") { await source.timelineCalls.count == 2 }
        try await waitUntil("the overview") { model.timeline?.scene == "Main.scene" }
    }

    @Test func aRefusedSubscriptionLeavesThePreviewWorking() async throws {
        // -32010: the project is not in the list.
        await source.setTimelineErrors([RemoteRPCError(code: -32010, message: "The project is not in the list.")])
        let model = makeModel()
        let task = Task { await model.run() }
        defer { task.cancel() }
        try await waitUntil("the subscription") { await source.timelineCalls.count == 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.timeline == nil)
        #expect(model.loadState == .loaded)

        // Another scene asks again.
        await model.selectScene("Scenes/Intro.scene")
        #expect(model.timeline?.scene == "Scenes/Intro.scene")
    }

    @Test func aTapOnABarSeeksToItsElementsStart() async throws {
        let model = makeModel()
        let task = try await start(model)
        defer { task.cancel() }
        let overview = try #require(model.timeline)
        let layout = TimelineOverviewLayout(overview: overview, viewportWidth: 216)
        // 10 s over 200 points.
        #expect(layout.pointsPerSecond == 20)

        let title = layout.frame(of: overview.tracks[0].elements[0], row: 0)
        #expect(title == CGRect(x: 28, y: TimelineOverviewLayout.rulerHeight, width: 40,
                                height: TimelineOverviewLayout.rowHeight))
        guard case .element(let element) = layout.target(at: CGPoint(x: title.midX, y: title.midY), in: overview)
        else { Issue.record("The tap missed the bar."); return }
        #expect(element.id == "t1")
        await model.seek(toElement: element)
        #expect(await source.calls.last == .seek(1))

        // An element that starts before the scene seeks to its start; its bar begins there.
        let early = overview.tracks[1].elements[0]
        let earlyFrame = layout.frame(of: early, row: 1)
        #expect(earlyFrame.minX == TimelineOverviewLayout.padding)
        #expect(layout.target(at: CGPoint(x: earlyFrame.minX + 10, y: earlyFrame.midY), in: overview)
            == .element(early))
        await model.seek(toElement: early)
        #expect(await source.calls.last == .seek(0))

        // Between bars, and on the ruler, the time under the tap.
        #expect(layout.target(at: CGPoint(x: layout.x(7), y: title.midY), in: overview) == .time(7))
        #expect(layout.target(at: CGPoint(x: layout.x(2), y: 4), in: overview) == .time(2))
        #expect(layout.target(at: CGPoint(x: 500, y: 4), in: overview) == .time(10))
    }

    @Test func zoomSpreadsTheSceneOut() {
        let overview = StubPreviewSource.overview()
        let fit = TimelineOverviewLayout(overview: overview, viewportWidth: 216)
        let zoomed = TimelineOverviewLayout(overview: overview, viewportWidth: 216, zoom: 4)
        #expect(zoomed.pointsPerSecond == 80)
        #expect(zoomed.contentSize.width == 816)
        #expect(fit.contentSize.width == 216)
        #expect(TimelineOverviewLayout.maxZoom(overview: overview, viewportWidth: 216) == 8)
        let huge = TimelineOverviewLayout(overview: overview, viewportWidth: 216, zoom: 100)
        #expect(huge.pointsPerSecond == TimelineOverviewLayout.maxPointsPerSecond)
        #expect(fit.contentSize.height == TimelineOverviewLayout.height(rows: 2))
    }

    @Test func clampsNumbersADesktopShouldNeverSend() {
        var overview = StubPreviewSource.overview()
        overview.duration = .infinity
        overview.tracks[0].elements[0].length = .nan
        overview.tracks[1].elements[1].start = 1e300
        let layout = TimelineOverviewLayout(overview: overview, viewportWidth: 216)
        #expect(layout.span == TimelineOverviewLayout.maxDuration)
        #expect(layout.contentSize.width.isFinite)
        #expect(layout.frame(of: overview.tracks[1].elements[1], row: 1).minX.isFinite)
        #expect(layout.tickStep() == 7200)
    }

    @Test func notesHowManyElementsAreShownWhenSomeWereLeftOut() {
        #expect(PreviewModel.truncationNote(StubPreviewSource.overview()) == nil)
        let note = PreviewModel.truncationNote(StubPreviewSource.overview(elementCount: 1200))
        #expect(note == "Showing 3 of \(1200.formatted()) elements")
    }
}

/// Timecodes and frame rates as the desktop writes them.
struct PreviewTimecodeTests {
    @Test func readsFrameRates() {
        #expect(PreviewFrameRate("30000/1001").framesPerSecond == 30000.0 / 1001)
        #expect(PreviewFrameRate("60/1").timecodeBase == 60)
        #expect(PreviewFrameRate("24000/1001").timecodeBase == 24)
        #expect(PreviewFrameRate("nonsense") == PreviewFrameRate("30/1"))
        #expect(PreviewFrameRate("30/0") == PreviewFrameRate("30/1"))
        #expect(PreviewFrameRate("30000/1001").label == "29.97 fps")
        #expect(PreviewFrameRate("25/1").label == "25 fps")
    }

    @Test func formatsTimecodes() {
        let thirty = PreviewFrameRate("30/1")
        #expect(PreviewTimecode.format(0, rate: thirty, showsHours: false) == "00:00:00")
        #expect(PreviewTimecode.format(83.4, rate: thirty, showsHours: false) == "01:23:12")
        #expect(PreviewTimecode.format(3725.5, rate: thirty, showsHours: true) == "01:02:05:15")
        // 29.97: frame 31 is the second frame of second 1.
        let ntsc = PreviewFrameRate("30000/1001")
        #expect(PreviewTimecode.format(ntsc.time(ofFrame: 31), rate: ntsc, showsHours: false) == "00:01:01")
        #expect(PreviewTimecode.format(ntsc.time(ofFrame: 29), rate: ntsc, showsHours: false) == "00:00:29")
    }

    @Test func formatsClockReadouts() {
        #expect(PreviewTimecode.clock(0, showsHours: false) == "0:00")
        #expect(PreviewTimecode.clock(12.9, showsHours: false) == "0:12")
        #expect(PreviewTimecode.clock(724, showsHours: false) == "12:04")
        // Past an hour without the hours field, the minutes keep counting.
        #expect(PreviewTimecode.clock(3725, showsHours: false) == "62:05")
        #expect(PreviewTimecode.clock(3725, showsHours: true) == "1:02:05")
        #expect(PreviewTimecode.clock(-3, showsHours: false) == "0:00")
        #expect(PreviewTimecode.clock(.nan, showsHours: false) == "0:00")
    }

    @Test func findsTheLastFrame() {
        let thirty = PreviewFrameRate("30/1")
        #expect(abs(thirty.lastFrameTime(duration: 10) - 299.0 / 30) < 1e-9)
        #expect(abs(thirty.lastFrameTime(duration: 10.01) - 300.0 / 30) < 1e-9)
        #expect(thirty.lastFrameTime(duration: 0) == 0)
        #expect(thirty.frame(at: thirty.time(ofFrame: 7)) == 7)
    }
}
