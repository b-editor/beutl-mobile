import Foundation
import Synchronization
import Testing
@testable import BeutlMobile

/// The transports the preview's control channel offers as WebRTC reports the channel and the peer.
struct PreviewControlChannelTests {
    /// What the channel offered and what it was given to send.
    private final class Recorder: Sendable {
        private let state = Mutex((transports: [any RemoteTransport](), frames: [String](), takesFrames: true))

        var transports: [any RemoteTransport] { state.withLock { $0.transports } }
        var frames: [String] { state.withLock { $0.frames } }

        func offer(_ transport: any RemoteTransport) { state.withLock { $0.transports.append(transport) } }
        func refuseFrames() { state.withLock { $0.takesFrames = false } }

        func send(_ frame: String) -> Bool {
            state.withLock { state in
                if state.takesFrames { state.frames.append(frame) }
                return state.takesFrames
            }
        }
    }

    private let recorder = Recorder()

    private func makeChannel() -> PreviewControlChannel {
        PreviewControlChannel(retryDelay: .milliseconds(10)) { [recorder] in recorder.offer($0) }
    }

    private func open(_ channel: PreviewControlChannel) {
        channel.opened { [recorder] in recorder.send($0) }
    }

    @Test func offersATransportOnceTheChannelIsOpenAndThePeerConnected() async throws {
        let channel = makeChannel()
        channel.peerChanged(isConnected: true)
        #expect(recorder.transports.isEmpty)
        open(channel)
        // Reported again, as WebRTC may: the transport in use stays.
        channel.peerChanged(isConnected: true)
        #expect(recorder.transports.count == 1)

        let transport = try #require(recorder.transports.first)
        #expect(transport.isDirect)
        try await transport.send("hello")
        #expect(recorder.frames == ["hello"])
        channel.received("welcome")
        #expect(try await transport.receive() == "welcome")
    }

    @Test func losingThePathEndsTheTransportAndRegainingItOffersAnother() async throws {
        let channel = makeChannel()
        open(channel)
        channel.peerChanged(isConnected: true)
        let first = try #require(recorder.transports.first)
        channel.received("last")

        channel.peerChanged(isConnected: false)
        // What arrived before the loss is still read.
        #expect(try await first.receive() == "last")
        #expect(try await first.receive() == nil)
        await #expect(throws: RemoteTransportClosedError.self) { try await first.send("late") }
        #expect(recorder.frames.isEmpty)

        // A frame between two transports belongs to a link that has ended.
        channel.received("stale")
        channel.peerChanged(isConnected: true)
        #expect(recorder.transports.count == 2)
        let second = try #require(recorder.transports.last)
        channel.received("fresh")
        #expect(try await second.receive() == "fresh")
    }

    @Test func offersAnotherTransportAWhileAfterTheSessionGaveOneUp() async throws {
        let channel = makeChannel()
        open(channel)
        channel.peerChanged(isConnected: true)
        let first = try #require(recorder.transports.first)
        await first.close()
        #expect(try await first.receive() == nil)
        try await eventually("another transport") { [recorder] in recorder.transports.count == 2 }
        let second = try #require(recorder.transports.last)
        channel.received("fresh")
        #expect(try await second.receive() == "fresh")

        // Not once the stream has closed.
        await second.close()
        channel.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.transports.count == 2)
    }

    @Test func aFrameTheChannelDoesNotTakeFails() async throws {
        let channel = makeChannel()
        open(channel)
        channel.peerChanged(isConnected: true)
        let transport = try #require(recorder.transports.first)
        recorder.refuseFrames()
        await #expect(throws: RemoteTransportClosedError.self) { try await transport.send("hello") }
    }

    @Test(arguments: [true, false]) func closingEndsTheTransportForGood(byThePhone: Bool) async throws {
        let channel = makeChannel()
        open(channel)
        channel.peerChanged(isConnected: true)
        let transport = try #require(recorder.transports.first)
        if byThePhone { channel.close() } else { channel.closed() }
        #expect(try await transport.receive() == nil)
        channel.peerChanged(isConnected: false)
        channel.peerChanged(isConnected: true)
        #expect(recorder.transports.count == 1)
    }
}
