import Foundation
import Synchronization

/// The stream's `beutl-control` DataChannel as transports for the remote control session (b-editor/beutl
/// `docs/remote-control/README.md`, "WebRTC DataChannel"): each text message is one frame.
///
/// It offers a transport while the channel is open and the peer is connected. When the path to the desktop is lost the
/// transport ends, though the channel stays open: the session goes back to the relay at once, which also carries the
/// candidates that can repair the path. Another transport is offered when the path is back, and a while after the
/// session gave one up although the path is there, as when the desktop did not answer on it.
///
/// WebRTC reports to it on threads of its own, on which its functions must not be called. Nothing here does: a
/// transport sends from the task of the session's link.
final class PreviewControlChannel: Sendable {
    private struct State {
        /// Hands a frame to the channel and says whether the channel took it; nil while the channel is not open.
        var send: (@Sendable (String) -> Bool)?
        var isConnected = false
        var isClosed = false
        /// The transport offered last, until the path is lost or the session has given it up.
        var transport: Transport?
    }

    private let state = Mutex(State())
    private let retryDelay: Duration
    private let onTransport: @Sendable (any RemoteTransport) -> Void

    /// - Parameters:
    ///   - retryDelay: how long after the session gave a transport up it is offered another.
    ///   - onTransport: takes ownership of each transport, on the thread that reported the change.
    init(retryDelay: Duration = .seconds(5), onTransport: @escaping @Sendable (any RemoteTransport) -> Void) {
        self.retryDelay = retryDelay
        self.onTransport = onTransport
    }

    /// The channel opened. `send` hands a frame to it and says whether it took the frame.
    func opened(send: @escaping @Sendable (String) -> Bool) {
        update { $0.send = send }
    }

    /// The channel closed.
    func closed() {
        update { $0.send = nil }
    }

    /// The peer connected, or lost its path.
    func peerChanged(isConnected: Bool) {
        update { $0.isConnected = isConnected }
    }

    /// A text message arrived. One that arrives between two transports belongs to a link that has ended.
    func received(_ frame: String) {
        state.withLock { $0.transport }?.incoming.push(frame)
    }

    /// Ends the transport and offers no more, as when the stream closes.
    func close() {
        update {
            $0.isClosed = true
            $0.send = nil
        }
    }

    private func update(_ change: (inout State) -> Void) {
        let (ended, offered) = state.withLock { state -> (Transport?, Transport?) in
            change(&state)
            if let send = state.send, state.isConnected, !state.isClosed {
                guard state.transport == nil else { return (nil, nil) }
                let transport = Transport(sendFrame: send) { [weak self] in self?.gaveUp($0) }
                state.transport = transport
                return (nil, transport)
            }
            defer { state.transport = nil }
            return (state.transport, nil)
        }
        ended?.incoming.finish()
        if let offered { onTransport(offered) }
    }

    /// The session closed a transport. One it closes because the path was lost is not the current one any more.
    private func gaveUp(_ transport: Transport) {
        guard state.withLock({ $0.transport === transport }) else { return }
        Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            self?.update { if $0.transport === transport { $0.transport = nil } }
        }
    }

    /// The channel from when the path came up until it is lost.
    private final class Transport: RemoteTransport {
        let isDirect = true
        let incoming = AsyncQueue<String>()
        private let sendFrame: @Sendable (String) -> Bool
        private let onClose: @Sendable (Transport) -> Void

        init(sendFrame: @escaping @Sendable (String) -> Bool, onClose: @escaping @Sendable (Transport) -> Void) {
            self.sendFrame = sendFrame
            self.onClose = onClose
        }

        func send(_ frame: String) async throws {
            guard !incoming.isFinished, sendFrame(frame) else { throw RemoteTransportClosedError() }
        }

        func receive() async throws -> String? {
            await incoming.next()
        }

        /// The channel stays open for the transport after this one.
        func close() async {
            incoming.finish()
            onClose(self)
        }
    }
}
