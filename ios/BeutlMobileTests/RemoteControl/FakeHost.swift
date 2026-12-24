import Foundation
import Synchronization
@testable import BeutlMobile

struct TimedOut: Error, CustomStringConvertible {
    let description: String
}

/// A request-deadline waiter for tests: deadlines fire only when the test calls ``fireNext(_:)``, so a slow CI
/// simulator cannot make an answered request time out. Deadlines that are never fired sleep until their request is
/// answered and cancels the task.
final class DeadlineController: Sendable {
    private struct State {
        var immediate = 0
        var pending: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    }

    private let state = Mutex(State())

    func fireNext(_ count: Int = 1) {
        let resuming: [CheckedContinuation<Void, any Error>] = state.withLock { state in
            let taken = min(count, state.pending.count)
            let resuming = state.pending.prefix(taken).map(\.continuation)
            state.pending.removeFirst(taken)
            state.immediate += count - taken
            return resuming
        }
        for continuation in resuming { continuation.resume() }
    }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] _ in
            let id = UUID()
            enum Outcome { case cancelled, immediate, wait }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    let outcome: Outcome = state.withLock { state in
                        if Task.isCancelled { return .cancelled }
                        if state.immediate > 0 {
                            state.immediate -= 1
                            return .immediate
                        }
                        state.pending.append((id, continuation))
                        return .wait
                    }
                    switch outcome {
                    case .cancelled: continuation.resume(throwing: CancellationError())
                    case .immediate: continuation.resume()
                    case .wait: break
                    }
                }
            } onCancel: {
                let removed: CheckedContinuation<Void, any Error>? = state.withLock { state in
                    guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return nil }
                    return state.pending.remove(at: index).continuation
                }
                removed?.resume(throwing: CancellationError())
            }
        }
    }
}

/// How many 5 ms polls the waits below make before they give up: about 5 s on an idle machine. They count polls
/// rather than wall-clock time, because the CI runner (3 cores, busy with the simulator's own daemons just after it
/// boots) can starve the test process for many seconds; a stall then costs one poll, not the whole budget.
let pollBudget = 1000

/// Polls until the condition holds, for state that changes on other tasks.
func eventually(
    _ what: String = "condition", polls budget: Int = pollBudget, _ condition: @Sendable () async -> Bool
) async throws {
    var polls = 0
    while !(await condition()) {
        guard polls < budget else { throw TimedOut(description: "Timed out waiting for \(what).") }
        polls += 1
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Waits for the next value of a queue, failing after ``pollBudget`` polls without one.
func next<T: Sendable>(_ queue: AsyncQueue<T>) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { await queue.next() }
        group.addTask {
            for _ in 0..<pollBudget { try await Task.sleep(for: .milliseconds(5)) }
            return nil
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() ?? nil else { throw TimedOut(description: "Timed out waiting for a value.") }
        return value
    }
}

/// The desktop's side, enough of it to test the client: the handshake, `open`/`opened`, numbering, acks, resend and
/// `initialize`. Every request or notification other than initialize lands in `received`.
actor FakeHost {
    let identity = RemoteIdentity.generate()
    var reject: RemoteRejectReason?
    var capabilities = ["threads"]
    /// Starts a new session on every open, as after a restart.
    var forgetsSessions = false

    let received = AsyncQueue<JSONValue>()
    private(set) var opens: [RemoteOpenMessage] = []
    /// Whether the session runs on a direct transport, which decides how the desktop sends a file.
    var isDirect: Bool { link?.isDirect ?? false }
    private(set) var handshakes = 0
    /// The last `ack` message the client sent.
    private(set) var lastAck = 0
    private var sessionId = ""
    private var sessionCount = 0
    private var receivedSeq = 0
    private var sent = 0
    private var unacked: [RemoteDataMessage] = []
    private var link: RemoteLink?
    private var transport: (any RemoteTransport)?

    var publicKey: RemotePublicKey { identity.publicKey }

    func set(reject: RemoteRejectReason?) { self.reject = reject }
    func set(forgetsSessions: Bool) { self.forgetsSessions = forgetsSessions }
    func set(capabilities: [String]) { self.capabilities = capabilities }

    /// Serves one transport, as the desktop does for each hello.
    func serve(_ transport: any RemoteTransport) async {
        guard let text = try? await transport.receive(), case .hello(let hello)? = try? RemoteWire.decodeFrame(text),
              let client = RemotePublicKey(hello.from)
        else {
            await transport.close()
            return
        }
        handshakes += 1
        // The desktop checks the version and the recipient before trust, as acceptHello expects of its caller.
        let refusal: RemoteRejectReason? = if hello.version != RemoteProtocolConstants.wireVersion {
            .unsupportedVersion
        } else if hello.to != identity.publicKey.value {
            .wrongHost
        } else {
            reject
        }
        if let refusal {
            try? await transport.send(RemoteWire.encodeText(RemoteFrame.reject(RemoteRejectFrame(reason: refusal))))
            await transport.close()
            return
        }
        guard let (welcome, cipher) = try? RemoteHandshake.acceptHello(host: identity, client: client, hello: hello) else {
            await transport.close()
            return
        }
        try? await transport.send(RemoteWire.encodeText(RemoteFrame.welcome(welcome)))
        let link = RemoteLink(transport: transport, cipher: cipher)
        Task { await self.accept(link, over: transport) }
    }

    /// Moves the session to a link once its client opens it, as the desktop does: until then the session goes on over
    /// the earlier link.
    private func accept(_ link: RemoteLink, over transport: any RemoteTransport) async {
        guard case .open(let open)? = try? await link.receive() else {
            await link.dispose()
            return
        }
        // Closed before the answer goes out, so that the client's next hello on the same channel cannot come first. The
        // desktop closes it right after.
        let previous = self.link
        self.link = nil
        await previous?.dispose()
        self.link = link
        self.transport = transport
        opens.append(open)
        if let resume = open.resume, resume.session == sessionId, !forgetsSessions {
            dropAcknowledged(resume.received)
            link.post(.opened(RemoteOpenedMessage(session: sessionId, resumed: true, received: receivedSeq)))
            for var message in unacked {
                message.ack = receivedSeq
                link.post(.message(message))
            }
        } else {
            sessionCount += 1
            sessionId = "session-\(sessionCount)"
            receivedSeq = 0
            sent = 0
            unacked = []
            link.post(.opened(RemoteOpenedMessage(session: sessionId, resumed: false, received: 0)))
        }
        Task { await self.pump(link) }
    }

    /// Ends the current transport, as when the network drops. The session stays.
    func drop() async {
        let link = self.link
        self.link = nil
        await link?.dispose()
    }

    /// Sends text that is not a valid sealed frame for this link.
    func sendRaw(_ text: String) async throws {
        try await transport?.send(text)
    }

    /// Sends a session message as is, for numbering tests.
    func post(_ message: RemoteSessionMessage) {
        link?.post(message)
    }

    var receivedPosition: Int { receivedSeq }

    func respond(to request: JSONValue, result: JSONValue) {
        guard case .object(let members) = request, let id = members["id"] else { return }
        send(JSONRPC.result(id: id, result: result))
    }

    func respondError(to request: JSONValue, code: Int, message: String) {
        guard case .object(let members) = request else { return }
        send(JSONRPC.error(id: members["id"], code: code, message: message))
    }

    func notifyClient(_ method: String, params: JSONValue? = nil) {
        var members: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { members["params"] = params }
        send(.object(members))
    }

    func closeSession(reason: String) {
        link?.post(.close(RemoteCloseMessage(reason: reason)))
    }

    private func send(_ body: JSONValue) {
        sent += 1
        let message = RemoteDataMessage(seq: sent, ack: receivedSeq, body: body)
        unacked.append(message)
        link?.post(.message(message))
    }

    private func dropAcknowledged(_ ack: Int) {
        unacked.removeAll { $0.seq <= ack }
    }

    private func pump(_ link: RemoteLink) async {
        while let message = try? await link.receive() {
            guard self.link === link else { return }
            switch message {
            case .message(let data):
                dropAcknowledged(data.ack)
                guard data.seq == receivedSeq + 1 else { continue }
                receivedSeq = data.seq
                handle(data.body)
            case .ack(let ack):
                lastAck = ack.ack
                dropAcknowledged(ack.ack)
            default:
                break
            }
        }
        if self.link === link { self.link = nil }
        await link.dispose()
    }

    private func handle(_ body: JSONValue) {
        guard case .object(let members) = body, members["method"] == "initialize", let id = members["id"] else {
            received.push(body)
            return
        }
        let result = RemoteInitializeResult(
            protocolVersion: 1, capabilities: capabilities, host: RemotePeerInfo(name: "Beutl", version: "2.0.0"))
        send(JSONRPC.result(id: id, result: try? JSONValue.encode(result)))
    }
}

extension JSONValue {
    subscript(_ key: String) -> JSONValue? {
        guard case .object(let members) = self else { return nil }
        return members[key]
    }
}
