import Foundation
import SwiftUI
@preconcurrency import WebRTC

/// The stream's video track, for ``PreviewVideoView``.
@MainActor
final class PreviewVideoTrack {
    fileprivate let track: RTCVideoTrack

    fileprivate init(track: RTCVideoTrack) {
        self.track = track
    }
}

/// A ``PreviewPeer`` on WebRTC (stasel/WebRTC, Google's libwebrtc): a receive-only peer connection made as the Beutl
/// Web viewer makes it, so the desktop answers it with the same VP8 stream.
@MainActor
final class WebRTCPreviewPeer: PreviewPeer {
    /// One factory for the app: it owns WebRTC's threads. It plays audio through ``PlaybackOnlyAudioDevice``, so the
    /// preview never turns the microphone on.
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(),
            audioDevice: PlaybackOnlyAudioDevice())
    }()

    let events: AsyncStream<PreviewPeerEvent>
    private(set) var picture: PreviewPicture = .none
    private let connection: RTCPeerConnection?
    private let observer: Observer
    /// Kept so the negotiated channels stay open; the phone does not use them yet.
    private var channels: [RTCDataChannel] = []

    init(iceServers: [RemoteIceServer]) {
        let (events, continuation) = AsyncStream.makeStream(of: PreviewPeerEvent.self)
        self.events = events
        let observer = Observer(continuation: continuation)
        self.observer = observer

        let configuration = RTCConfiguration()
        configuration.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        configuration.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let made = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: observer)
        connection = made
        guard let connection = made else {
            continuation.yield(.state(.failed))
            return
        }

        let video = RTCRtpTransceiverInit()
        video.direction = .recvOnly
        let videoTransceiver = connection.addTransceiver(of: .video, init: video)
        // Audio is offered as the Beutl Web viewer does: the desktop sends what its own player plays.
        let audio = RTCRtpTransceiverInit()
        audio.direction = .recvOnly
        connection.addTransceiver(of: .audio, init: audio)
        for (label, id) in [("beutl-playback", Int32(0)), ("beutl-control", Int32(1))] {
            let channel = RTCDataChannelConfiguration()
            channel.isNegotiated = true
            channel.channelId = id
            channel.isOrdered = true
            if let made = connection.dataChannel(forLabel: label, configuration: channel) { channels.append(made) }
        }
        if let track = videoTransceiver?.receiver.track as? RTCVideoTrack {
            picture = .video(PreviewVideoTrack(track: track))
        }
    }

    func makeOffer() async throws -> String {
        guard let connection else { throw PreviewPeerError.unavailable }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            connection.offer(for: constraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? PreviewPeerError.unavailable)
                }
            }
        }
        try await setDescription(offer, local: true)
        return offer.sdp
    }

    func setAnswer(_ sdp: String) async throws {
        try await setDescription(RTCSessionDescription(type: .answer, sdp: sdp), local: false)
    }

    func addCandidate(_ candidate: String, sdpMid: String?) async throws {
        guard let connection else { throw PreviewPeerError.unavailable }
        // The m-lines are video, audio and data, in that order, with mids "0", "1" and "2".
        let mid = sdpMid ?? "0"
        let ice = RTCIceCandidate(sdp: candidate, sdpMLineIndex: Int32(mid) ?? 0, sdpMid: mid)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.add(ice) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func close() {
        for channel in channels { channel.close() }
        channels = []
        connection?.close()
        observer.finish()
        picture = .none
    }

    private func setDescription(_ description: RTCSessionDescription, local: Bool) async throws {
        guard let connection else { throw PreviewPeerError.unavailable }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let done: @Sendable ((any Error)?) -> Void = { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            if local {
                connection.setLocalDescription(description, completionHandler: done)
            } else {
                connection.setRemoteDescription(description, completionHandler: done)
            }
        }
    }

    /// The peer connection's delegate, called on WebRTC's signaling thread: it only forwards to the event stream.
    private final class Observer: NSObject, RTCPeerConnectionDelegate, @unchecked Sendable {
        private let continuation: AsyncStream<PreviewPeerEvent>.Continuation

        init(continuation: AsyncStream<PreviewPeerEvent>.Continuation) {
            self.continuation = continuation
        }

        func finish() { continuation.finish() }

        func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
            continuation.yield(.candidate(candidate.sdp, sdpMid: candidate.sdpMid))
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
            let state: PreviewPeerState = switch newState {
            case .new: .new
            case .connecting: .connecting
            case .connected: .connected
            case .disconnected: .disconnected
            case .failed: .failed
            case .closed: .closed
            @unknown default: .connecting
            }
            continuation.yield(.state(state))
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    }
}

enum PreviewPeerError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        String(localized: "The phone couldn’t start a stream.")
    }
}

/// Draws a ``PreviewVideoTrack``, fitted inside its frame.
struct PreviewVideoView: UIViewRepresentable {
    let track: PreviewVideoTrack

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFit
        view.backgroundColor = .black
        track.track.add(view)
        context.coordinator.track = track
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.track.remove(view)
        track.track.add(view)
        context.coordinator.track = track
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.track?.track.remove(view)
        coordinator.track = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var track: PreviewVideoTrack?
    }
}
