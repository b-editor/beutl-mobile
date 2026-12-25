import Foundation
import UIKit

/// The `playback` and `preview` methods (b-editor/beutl `docs/remote-control/README.md`, "Playback").
enum RemotePlaybackMethods {
    static let capability = "playback"
    /// ``RemotePreviewQuality/reduced`` for ``setQuality``.
    static let reducedCapability = "playback.reduced"
    static let state = "playback/state"
    static let play = "playback/play"
    static let pause = "playback/pause"
    static let seek = "playback/seek"
    static let step = "playback/step"
    static let setResolution = "playback/setResolution"
    static let changed = "playback/changed"

    static let offer = "preview/offer"
    static let candidate = "preview/candidate"
    static let setQuality = "preview/setQuality"
    static let close = "preview/close"
    static let signal = "preview/signal"
}

/// The `timeline` methods (b-editor/beutl `docs/remote-control/README.md`, "Timeline"): a read-only overview of a
/// scene's tracks and elements for the preview screen.
enum RemoteTimelineMethods {
    static let capability = "timeline"
    static let subscribe = "timeline/subscribe"
    static let unsubscribe = "timeline/unsubscribe"
    static let changed = "timeline/changed"
}

/// The desktop's Beutl cannot send a timeline overview; it is older than this app. The preview works without it.
struct RemoteTimelineUnsupportedError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Update Beutl on the desktop to see the timeline here.")
    }
}

/// The desktop's Beutl cannot stream a preview to phones; it is older than this app.
struct RemotePlaybackUnsupportedError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Update Beutl on the desktop to see the preview here.")
    }
}

/// The desktop's Beutl cannot stream at ``RemotePreviewQuality/reduced``; it is older than this app.
struct RemoteReducedQualityUnsupportedError: Error, Equatable, Sendable {}

/// The ICE servers the phone's peer connection uses, and that its offer asks the desktop to use. STUN finds most
/// paths; on the same network none are needed.
enum PreviewIceServers {
    static let standard = [RemoteIceServer(urls: ["stun:stun.cloudflare.com:3478", "stun:stun.l.google.com:19302"])]
}

enum PreviewIceServersError: Error, Equatable, Sendable {
    case empty
}

/// Where the preview screen's data comes from: the desktop's `playback/*` and `preview/*` methods.
///
/// ``RemotePreviewSource`` implements it over a desktop's connection; ``FakePreviewSource`` plays a made-up scene for
/// screenshots and previews. The phone's playhead is its own: the desktop's player is left as it is.
protocol PreviewSource: Sendable {
    /// `playback/state`: the playback, made when the project has none. `scene` switches to another scene of
    /// `projects/open` and plays it from its start.
    func state(projectId: String, scene: String?) async throws -> RemotePlaybackState
    /// `playback/play`.
    func play(projectId: String) async throws -> RemotePlaybackState
    /// `playback/pause`.
    func pause(projectId: String) async throws -> RemotePlaybackState
    /// `playback/seek`: seconds from the scene's start; the desktop lands on the frame at or before it.
    func seek(projectId: String, time: Double) async throws -> RemotePlaybackState
    /// `playback/step`: frames forward when positive, back when negative. Playback pauses first.
    func step(projectId: String, frames: Int) async throws -> RemotePlaybackState
    /// `playback/setResolution`.
    func setResolution(projectId: String, resolution: RemotePlaybackResolution) async throws -> RemotePlaybackState

    /// `preview/offer`: starts the project's stream, or replaces its peer connection.
    func offer(_ params: RemotePreviewOfferParams) async throws
    /// `preview/candidate`: one of the phone's ICE candidates.
    func candidate(_ params: RemotePreviewCandidateParams) async throws
    /// `preview/setQuality`. Throws ``RemoteReducedQualityUnsupportedError`` for `reduced` on a desktop without it.
    func setQuality(projectId: String, mode: RemotePreviewQuality) async throws
    /// `preview/close`: ends the stream and keeps the playhead. Never throws: the screen is going away.
    func close(projectId: String) async

    /// `timeline/subscribe`: the scene's overview, followed by `timeline/changed` in ``events(projectId:)``.
    /// Subscribing again with another scene switches to it.
    func subscribeTimeline(projectId: String, scene: String?) async throws -> RemoteTimelineOverview
    /// `timeline/unsubscribe`. Never throws: the screen is going away.
    func unsubscribeTimeline(projectId: String) async

    /// The project's `playback/changed`, `timeline/changed` and `preview/signal` notifications, and ``PreviewEvent/resync`` when the
    /// desktop started a new session, which forgot the playback and its stream. Ends when the stream is dropped.
    func events(projectId: String) async -> AsyncStream<PreviewEvent>

    /// STUN and short-lived TURN servers for a relayed attempt from Beutl Web.
    func turnIceServers() async throws -> [RemoteIceServer]

    /// The peer connection that receives the stream.
    @MainActor func makePeer(projectId: String, iceServers: [RemoteIceServer], relayOnly: Bool) -> any PreviewPeer
}

extension PreviewSource {
    func turnIceServers() async throws -> [RemoteIceServer] { PreviewIceServers.standard }
}

/// What ``PreviewSource/events(projectId:)`` delivers, in order.
enum PreviewEvent: Sendable, Equatable {
    case changed(RemotePlaybackState)
    case signal(RemotePreviewSignal)
    /// `timeline/changed`: the whole overview of the subscribed scene.
    case timeline(RemoteTimelineOverview)
    /// The desktop started a new session in place of the earlier one: fetch the state and offer again.
    case resync
}

/// The phone's end of the stream: a receive-only WebRTC peer connection.
///
/// ``WebRTCPreviewPeer`` implements it with WebRTC; fakes stand in for tests and screenshots.
@MainActor
protocol PreviewPeer: AnyObject {
    /// Local ICE candidates and state changes, until ``close()``.
    var events: AsyncStream<PreviewPeerEvent> { get }
    /// Pictures from the stream, for the agent screen's backdrop and the shared swipe picture. A few frames a
    /// second are enough; the preview draws the video track itself.
    var frames: AsyncStream<UIImage> { get }
    /// What the screen draws.
    var picture: PreviewPicture { get }
    /// Creates the offer and sets it as the local description: receive-only video and audio, and the negotiated
    /// DataChannels `beutl-playback` (ID 0) and `beutl-control` (ID 1). Returns its SDP.
    func makeOffer() async throws -> String
    /// Sets the desktop's answer as the remote description.
    func setAnswer(_ sdp: String) async throws
    /// Adds one of the desktop's ICE candidates.
    func addCandidate(_ candidate: String, sdpMid: String?) async throws
    /// Turns the stream's sound off or back on.
    func setMuted(_ isMuted: Bool)
    func close()
}

/// A change of the phone's peer connection.
enum PreviewPeerEvent: Sendable, Equatable {
    /// A local ICE candidate to send to the desktop.
    case candidate(String, sdpMid: String?)
    /// The connection's new state.
    case state(PreviewPeerState)
}

/// The states of a peer connection that the screen tells apart, as `RTCPeerConnectionState`.
enum PreviewPeerState: String, Sendable, Equatable {
    case new
    case connecting
    case connected
    /// The path was lost for a moment; it may come back by itself.
    case disconnected
    case failed
    case closed
}

/// What a peer draws.
enum PreviewPicture {
    /// Nothing yet.
    case none
    /// The stream's video track.
    case video(PreviewVideoTrack)
    /// A generated picture that follows the playhead, for fake data.
    case pattern(hue: Double, title: String)

    /// Whether there is anything to draw.
    var isSome: Bool {
        if case .none = self { return false }
        return true
    }
}

/// The source while no desktop is chosen: nothing to play.
struct EmptyPreviewSource: PreviewSource {
    func state(projectId: String, scene: String?) async throws -> RemotePlaybackState { throw RemoteNotConnectedError() }
    func play(projectId: String) async throws -> RemotePlaybackState { throw RemoteNotConnectedError() }
    func pause(projectId: String) async throws -> RemotePlaybackState { throw RemoteNotConnectedError() }
    func seek(projectId: String, time: Double) async throws -> RemotePlaybackState { throw RemoteNotConnectedError() }
    func step(projectId: String, frames: Int) async throws -> RemotePlaybackState { throw RemoteNotConnectedError() }

    func setResolution(projectId: String, resolution: RemotePlaybackResolution) async throws -> RemotePlaybackState {
        throw RemoteNotConnectedError()
    }

    func offer(_ params: RemotePreviewOfferParams) async throws { throw RemoteNotConnectedError() }
    func candidate(_ params: RemotePreviewCandidateParams) async throws { throw RemoteNotConnectedError() }
    func setQuality(projectId: String, mode: RemotePreviewQuality) async throws { throw RemoteNotConnectedError() }
    func close(projectId: String) async {}

    func subscribeTimeline(projectId: String, scene: String?) async throws -> RemoteTimelineOverview {
        throw RemoteNotConnectedError()
    }

    func unsubscribeTimeline(projectId: String) async {}
    func events(projectId: String) async -> AsyncStream<PreviewEvent> { AsyncStream { $0.finish() } }

    @MainActor func makePeer(projectId: String, iceServers: [RemoteIceServer], relayOnly: Bool) -> any PreviewPeer {
        NoPreviewPeer()
    }
}

/// A peer that never connects.
@MainActor
final class NoPreviewPeer: PreviewPeer {
    let events = AsyncStream<PreviewPeerEvent> { $0.finish() }
    let frames = AsyncStream<UIImage> { $0.finish() }
    var picture: PreviewPicture { .none }
    func makeOffer() async throws -> String { throw RemoteNotConnectedError() }
    func setAnswer(_ sdp: String) async throws {}
    func addCandidate(_ candidate: String, sdpMid: String?) async throws {}
    func setMuted(_ isMuted: Bool) {}
    func close() {}
}
