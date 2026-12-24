import Foundation
import Synchronization

/// Carries frames between two devices: a Beutl Web relay connection or the preview's WebRTC DataChannel. Each frame is
/// one JSON object as text. A transport delivers frames in order or ends; it never reorders or silently drops one.
protocol RemoteTransport: AnyObject, Sendable {
    /// True for a direct transport such as a WebRTC DataChannel, false for the Beutl Web relay.
    var isDirect: Bool { get }

    func send(_ frame: String) async throws

    /// Returns nil once the transport has closed, or when the calling task is cancelled.
    func receive() async throws -> String?

    /// Ends the transport. `receive()` returns nil afterwards, here and, where the medium allows, on the peer.
    func close() async
}

extension RemoteTransport {
    var isDirect: Bool { false }
}

/// A transport after the handshake: session messages go in, sealed frames come out. One writer task seals and sends
/// in the order messages were posted, so posting never blocks the caller. One reader calls `receive()`.
final class RemoteLink: Sendable {
    private let transport: any RemoteTransport
    private let outgoing: AsyncStream<RemoteSessionMessage>.Continuation
    private let opener: Mutex<RemoteCipher.Opener>
    private let writer: Task<Void, Never>
    private let closed = Mutex(false)

    init(transport: any RemoteTransport, cipher: RemoteCipher) {
        self.transport = transport
        opener = Mutex(cipher.opener)
        let (stream, continuation) = AsyncStream<RemoteSessionMessage>.makeStream()
        outgoing = continuation
        let sealer = cipher.sealer
        writer = Task {
            var sealer = sealer
            do {
                for await message in stream {
                    try await transport.send(RemoteWire.encodeText(RemoteFrame.sealed(sealer.seal(message))))
                }
            } catch {
                // A failed send ends the link; the reader sees it end and the session resumes on another link.
                await transport.close()
            }
        }
    }

    var isDirect: Bool { transport.isDirect }

    func post(_ message: RemoteSessionMessage) {
        outgoing.yield(message)
    }

    /// Returns nil once the link has ended. A frame that fails to open throws, which ends the link.
    func receive() async throws -> RemoteSessionMessage? {
        guard !closed.withLock({ $0 }), let text = try await transport.receive() else { return nil }
        guard case .sealed(let frame) = try RemoteWire.decodeFrame(text) else {
            throw RemoteProtocolError("Expected a sealed frame.")
        }
        return try opener.withLock { try $0.openMessage(frame) }
    }

    /// Sends what is already posted, waiting at most `flushTimeout`, then closes the transport.
    func close(flushTimeout: Duration) async {
        outgoing.finish()
        let writer = writer
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await writer.value }
            group.addTask { try? await Task.sleep(for: flushTimeout) }
            await group.next()
            group.cancelAll()
        }
        await dispose()
    }

    /// Closes the transport without sending what is still queued.
    func dispose() async {
        guard !closed.withLock({ closed in defer { closed = true }; return closed }) else { return }
        outgoing.finish()
        writer.cancel()
        await transport.close()
    }
}

/// Two in-memory transports joined back to back: what one sends, the other receives. For tests, previews and
/// anything that runs both ends in one process.
final class RemoteMemoryTransport: RemoteTransport {
    let isDirect: Bool
    private let incoming = AsyncQueue<String>()
    private let peer = Mutex<RemoteMemoryTransport?>(nil)

    private init(isDirect: Bool) {
        self.isDirect = isDirect
    }

    static func pair(isDirect: Bool = false) -> (RemoteMemoryTransport, RemoteMemoryTransport) {
        let a = RemoteMemoryTransport(isDirect: isDirect)
        let b = RemoteMemoryTransport(isDirect: isDirect)
        a.peer.withLock { $0 = b }
        b.peer.withLock { $0 = a }
        return (a, b)
    }

    var isClosed: Bool { incoming.isFinished }

    func send(_ frame: String) async throws {
        guard !incoming.isFinished, let peer = peer.withLock({ $0 }), peer.incoming.push(frame) else {
            throw RemoteTransportClosedError()
        }
    }

    func receive() async throws -> String? {
        await incoming.next()
    }

    func close() async {
        incoming.finish()
        let peer = peer.withLock { peer in defer { peer = nil }; return peer }
        peer?.incoming.finish()
    }
}
