import Foundation
import Testing
@preconcurrency import WebRTC
@testable import BeutlMobile

/// The desktop's end of a stream, on WebRTC in the same process: it answers the phone's offer with the same negotiated
/// channels, and a ``FakeHost`` serves its control channel. It sends no picture.
@MainActor
private final class DesktopPeer {
    private let candidates: AsyncStream<RTCIceCandidate>
    private let factory = RTCPeerConnectionFactory(
        encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(),
        audioDevice: PlaybackOnlyAudioDevice())
    private let connection: RTCPeerConnection
    private let observer: Observer
    private var channels: [RTCDataChannel] = []
    private var signaling: [Task<Void, any Error>] = []
    private var isConnected = false

    init(host: FakeHost) throws {
        let (candidates, continuation) = AsyncStream.makeStream(of: RTCIceCandidate.self)
        self.candidates = candidates
        observer = Observer(continuation: continuation, host: host)
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        connection = try #require(factory.peerConnection(
            with: configuration, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
            delegate: observer))
        for (label, id) in [("beutl-playback", Int32(0)), ("beutl-control", Int32(1))] {
            let configuration = RTCDataChannelConfiguration()
            configuration.isNegotiated = true
            configuration.channelId = id
            let channel = try #require(connection.dataChannel(forLabel: label, configuration: configuration))
            if label == "beutl-control" { channel.delegate = observer }
            channels.append(channel)
        }
    }

    /// Runs the signaling with the phone's peer, and returns once the two are connected.
    func connect(to phone: any PreviewPeer) async throws {
        try await connection.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: phone.makeOffer()))
        let answer = try await connection.answer(
            for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await connection.setLocalDescription(answer)
        try await phone.setAnswer(answer.sdp)
        let events = phone.events, candidates = candidates
        signaling = [
            Task {
                for await event in events {
                    switch event {
                    case .candidate(let line, sdpMid: let mid):
                        try await connection.add(RTCIceCandidate(
                            sdp: line, sdpMLineIndex: Int32(mid ?? "0") ?? 0, sdpMid: mid ?? "0"))
                    case .state(let state):
                        isConnected = state == .connected
                    }
                }
            },
            Task {
                for await candidate in candidates {
                    try await phone.addCandidate(candidate.sdp, sdpMid: candidate.sdpMid)
                }
            },
        ]
        try await eventually("the peers", polls: pollBudget / 2) { await self.isConnected }
    }

    func close() {
        for task in signaling { task.cancel() }
        connection.close()
    }

    /// Called on WebRTC's signaling thread only.
    private final class Observer: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
        private let continuation: AsyncStream<RTCIceCandidate>.Continuation
        private let host: FakeHost
        private var control: FakeHostChannel?

        init(continuation: AsyncStream<RTCIceCandidate>.Continuation, host: FakeHost) {
            self.continuation = continuation
            self.host = host
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
            continuation.yield(candidate)
        }

        func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
            if dataChannel.readyState == .open {
                control = FakeHostChannel(host: host) { frame in
                    dataChannel.sendData(RTCDataBuffer(data: Data(frame.utf8), isBinary: false))
                }
            } else if dataChannel.readyState == .closed {
                control?.closed()
            }
        }

        func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
            control?.received(String(decoding: buffer.data, as: UTF8.self))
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

/// The phone's peer against another WebRTC peer, over the machine's own network.
@MainActor
@Suite(.timeLimit(.minutes(4)))
struct WebRTCPreviewPeerTests {
    @Test func theSessionRunsOnTheStreamsControlChannelWhileItIsOpen() async throws {
        let phone = try await FakePhone.connect(capabilities: [RemotePlaybackMethods.capability])
        let session = try #require(phone.session)
        let (peer, desktop) = try await connectPeers(of: phone)

        try await eventually("the control channel") { phone.session?.isDirect == true }
        #expect(phone.session?.sessionId == session.sessionId)
        #expect(await phone.host.isDirect)

        // Near the largest message, which must fit in one message of the channel once it is sealed.
        let text = JSONValue.string(String(repeating: "あ", count: 42_000))
        async let echo = phone.connection.request("echo", params: text)
        let request = try await next(phone.host.received)
        #expect(request["params"] == text)
        await phone.host.respond(to: request, result: text)
        #expect(try await echo == text)

        // The phone closes the stream, as when it leaves the project.
        peer.close()
        try await eventually("the relay") { phone.session?.isDirect == false }
        #expect(phone.session?.sessionId == session.sessionId)
        async let last = phone.connection.request("projects/list")
        await phone.host.respond(to: try await next(phone.host.received), result: "over the relay")
        #expect(try await last == "over the relay")

        desktop.close()
        await phone.stop()
    }

    @Test func mutingTurnsOffTheStreamsAudioTrack() throws {
        let peer = WebRTCPreviewPeer(iceServers: [])
        defer { peer.close() }
        let sound = try #require(peer.sound)
        #expect(sound.kind == kRTCMediaStreamTrackKindAudio)
        #expect(sound.isEnabled)

        peer.setMuted(true)
        #expect(!sound.isEnabled)

        peer.setMuted(false)
        #expect(sound.isEnabled)
    }

    /// Connects the phone's peer to a desktop's. A network filter on the machine can hold up everything that two peers
    /// send each other, which says nothing about the app, so peers that do not connect are replaced a few times.
    private func connectPeers(of phone: FakePhone) async throws -> (phone: any PreviewPeer, desktop: DesktopPeer) {
        var attempts = 0
        while true {
            attempts += 1
            let peer = RemotePreviewSource(connection: phone.connection)
                .makePeer(projectId: "p", iceServers: [], relayOnly: false)
            let desktop = try DesktopPeer(host: phone.host)
            do {
                try await desktop.connect(to: peer)
                return (peer, desktop)
            } catch let error as TimedOut {
                peer.close()
                desktop.close()
                guard attempts < 5 else { throw error }
            }
        }
    }
}
