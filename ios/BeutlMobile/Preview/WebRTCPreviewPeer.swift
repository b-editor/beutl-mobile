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
/// Web viewer makes it, so the desktop answers it with the same VP8 stream. Its control channel can carry the remote
/// control session (``PreviewControlChannel``).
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
    let frames: AsyncStream<UIImage>
    private let frameRenderer: FrameRenderer
    private(set) var picture: PreviewPicture = .none
    private let connection: RTCPeerConnection?
    private let observer: Observer
    private let control: PreviewControlChannel
    /// The stream's audio.
    private(set) var sound: RTCMediaStreamTrack?
    /// Kept so the negotiated channels stay open. The phone does not use `beutl-playback`.
    private var channels: [RTCDataChannel] = []

    /// - Parameter onControlTransport: takes ownership of the transports of the control channel, on a thread of WebRTC's.
    init(
        iceServers: [RemoteIceServer], relayOnly: Bool = false,
        onControlTransport: @escaping @Sendable (any RemoteTransport) -> Void = { _ in }
    ) {
        let (events, continuation) = AsyncStream.makeStream(of: PreviewPeerEvent.self)
        self.events = events
        let control = PreviewControlChannel(onTransport: onControlTransport)
        self.control = control
        let observer = Observer(continuation: continuation, control: control)
        self.observer = observer
        let (frames, frameContinuation) = AsyncStream.makeStream(of: UIImage.self)
        self.frames = frames
        let frameRenderer = FrameRenderer(continuation: frameContinuation)
        self.frameRenderer = frameRenderer

        let configuration = RTCConfiguration()
        configuration.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        configuration.iceTransportPolicy = relayOnly ? .relay : .all
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        configuration.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let made = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: observer)
        connection = made
        guard let connection = made else {
            continuation.yield(.state(.failed))
            frameContinuation.finish()
            return
        }

        let video = RTCRtpTransceiverInit()
        video.direction = .recvOnly
        let videoTransceiver = connection.addTransceiver(of: .video, init: video)
        // Audio is offered as the Beutl Web viewer does: the desktop sends what its own player plays.
        let audio = RTCRtpTransceiverInit()
        audio.direction = .recvOnly
        sound = connection.addTransceiver(of: .audio, init: audio)?.receiver.track
        for (label, id) in [("beutl-playback", Int32(0)), ("beutl-control", Int32(1))] {
            let channel = RTCDataChannelConfiguration()
            channel.isNegotiated = true
            channel.channelId = id
            channel.isOrdered = true
            guard let made = connection.dataChannel(forLabel: label, configuration: channel) else { continue }
            if label == "beutl-control" { made.delegate = observer }
            channels.append(made)
        }
        if let track = videoTransceiver?.receiver.track as? RTCVideoTrack {
            picture = .video(PreviewVideoTrack(track: track))
            track.add(frameRenderer)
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

    func setMuted(_ isMuted: Bool) {
        sound?.isEnabled = !isMuted
    }

    func close() {
        // First, so that the session leaves the channel before it goes.
        control.close()
        if case .video(let video) = picture {
            video.track.remove(frameRenderer)
        }
        frameRenderer.finish()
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

    /// Draws the blurred backdrop from the stream: it decodes a frame into an image a few times a second, off the
    /// main thread. The preview's player draws the track itself at full frame rate.
    private final class FrameRenderer: NSObject, RTCVideoRenderer, @unchecked Sendable {
        private let continuation: AsyncStream<UIImage>.Continuation
        private let lock = NSLock()
        private var lastFrame: TimeInterval = 0
        /// The background stream is 4 frames a second; more would only cost decoding for a picture under a blur.
        private let interval: TimeInterval = 0.25

        init(continuation: AsyncStream<UIImage>.Continuation) {
            self.continuation = continuation
        }

        func finish() { continuation.finish() }

        func setSize(_ size: CGSize) {}

        func renderFrame(_ frame: RTCVideoFrame?) {
            guard let frame else { return }
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            guard now - lastFrame >= interval else {
                lock.unlock()
                return
            }
            lastFrame = now
            lock.unlock()
            guard let image = PreviewFrameImage.make(from: frame) else { return }
            continuation.yield(image)
        }
    }

    /// The delegate of the peer connection and of its control channel, called on WebRTC's signaling thread: it only
    /// forwards to the event stream and to the ``PreviewControlChannel``.
    private final class Observer: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
        private let continuation: AsyncStream<PreviewPeerEvent>.Continuation
        private let control: PreviewControlChannel

        init(continuation: AsyncStream<PreviewPeerEvent>.Continuation, control: PreviewControlChannel) {
            self.continuation = continuation
            self.control = control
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
            control.peerChanged(isConnected: state == .connected)
            continuation.yield(.state(state))
        }

        func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
            switch dataChannel.readyState {
            case .open:
                control.opened { frame in
                    dataChannel.sendData(RTCDataBuffer(data: Data(frame.utf8), isBinary: false))
                }
            case .closing, .closed:
                control.closed()
            case .connecting:
                break
            @unknown default:
                break
            }
        }

        func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
            // A frame is text; anything else is not the desktop's.
            guard !buffer.isBinary else { return }
            control.received(String(decoding: buffer.data, as: UTF8.self))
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

/// Turns a decoded frame into a small `UIImage` for the shared backdrop picture. The frame is sampled down to at
/// most ``maxDimension`` pixels on its longer side, which the blur hides, and its I420 YUV is converted to RGB.
enum PreviewFrameImage {
    static let maxDimension = 640

    nonisolated static func make(from frame: RTCVideoFrame) -> UIImage? {
        let source = frame.buffer.toI420()
        let width = Int(source.width)
        let height = Int(source.height)
        guard width > 0, height > 0 else { return nil }
        let step = max(1, Int((Double(max(width, height)) / Double(maxDimension)).rounded(.up)))
        let outputWidth = (width + step - 1) / step
        let outputHeight = (height + step - 1) / step
        let dataY = source.dataY
        let dataU = source.dataU
        let dataV = source.dataV
        let strideY = Int(source.strideY)
        let strideU = Int(source.strideU)
        let strideV = Int(source.strideV)
        let chromaWidth = max(1, Int(source.chromaWidth))
        let chromaHeight = max(1, Int(source.chromaHeight))
        var pixels = [UInt8](repeating: 255, count: outputWidth * outputHeight * 4)
        withExtendedLifetime(source) {
            pixels.withUnsafeMutableBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for outY in 0..<outputHeight {
                    let y = min(outY * step, height - 1)
                    let cy = min(y / 2, chromaHeight - 1)
                    for outX in 0..<outputWidth {
                        let x = min(outX * step, width - 1)
                        let cx = min(x / 2, chromaWidth - 1)
                        let luma = Int(dataY[y * strideY + x]) - 16
                        let cb = Int(dataU[cy * strideU + cx]) - 128
                        let cr = Int(dataV[cy * strideV + cx]) - 128
                        let r = (298 * luma + 409 * cr + 128) >> 8
                        let g = (298 * luma - 100 * cb - 208 * cr + 128) >> 8
                        let b = (298 * luma + 516 * cb + 128) >> 8
                        let offset = (outY * outputWidth + outX) * 4
                        bytes[offset] = UInt8(clamping: r)
                        bytes[offset + 1] = UInt8(clamping: g)
                        bytes[offset + 2] = UInt8(clamping: b)
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: outputWidth, height: outputHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: outputWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: image, scale: 1, orientation: orientation(for: frame.rotation))
    }

    private nonisolated static func orientation(for rotation: RTCVideoRotation) -> UIImage.Orientation {
        switch rotation.rawValue {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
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
