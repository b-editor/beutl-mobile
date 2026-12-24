import Foundation

/// A notification the host sent, such as an event.
struct RemoteNotification: Sendable, Equatable {
    let method: String
    let params: JSONValue?

    func decodeParams<T: Decodable>(as type: T.Type) throws -> T {
        try JSONValue.decode(type, from: params ?? .null)
    }
}

/// Answers a request the host sends to the phone. Throw `RemoteRPCError` to answer with a JSON-RPC error.
typealias RemoteRequestHandler = @Sendable (_ method: String, _ params: JSONValue?) async throws -> JSONValue?

struct RemoteSessionOptions: Sendable {
    var maxUnackedMessages = 4096
    /// The longest an acknowledgement waits for a message to ride on.
    var ackDelay: Duration = .milliseconds(200)
    /// Acknowledge at once after this many unacknowledged messages.
    var ackEvery = 32
    /// The longest a request waits for its answer, from the moment it is sent (including a session resume while it is
    /// queued). When it passes, the request fails with `RemoteRequestTimeoutError` and is cancelled with
    /// `$/cancelRequest`.
    var requestTimeout: Duration = .seconds(30)
    /// Waits for a request's deadline. Tests replace this to fire deadlines on demand; the default sleeps.
    var deadlineSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var requestHandler: RemoteRequestHandler?
    /// Receives every notification as well as the session's own subscribers, from the first one on.
    var notificationSink: (@Sendable (RemoteNotification) -> Void)?
}

/// How a session's current link ended.
enum RemoteSessionEnd: Sendable, Equatable {
    /// The transport ended; the session can resume on another one.
    case disconnected
    /// The session ended for good. Requests in flight have failed with `RemoteSessionClosedError`.
    case closed(reason: String?)
}

/// One logical conversation with a desktop. It outlives the transports under it: each message is numbered and kept
/// until the peer acknowledges it, so after a reconnect, or a move from the relay to a DataChannel, both sides send
/// again whatever the other has not received. JSON-RPC 2.0 runs on top.
///
/// Mirrors `RemoteSession` in b-editor/beutl `src/Beutl.RemoteControl/RemoteSession.cs`, client side.
actor RemoteSession {
    nonisolated let id: String
    /// The host's long-term key.
    nonisolated let peer: RemotePublicKey

    private let options: RemoteSessionOptions
    private var link: RemoteLink?
    private var unacked: [RemoteDataMessage] = []
    private var pending: [Int64: CheckedContinuation<JSONValue, any Error>] = [:]
    /// The deadlines of the requests in ``pending``, cancelled when their answer arrives.
    private var requestTimeouts: [Int64: Task<Void, Never>] = [:]
    private var incoming: [JSONValue: Task<Void, Never>] = [:]
    private var sent = 0
    private(set) var received = 0
    private var unackedReceived = 0
    private var ackScheduled = false
    private var nextRequestId: Int64 = 0
    private(set) var isClosed = false
    private(set) var closeReason: String?
    private var endWaiters: [CheckedContinuation<RemoteSessionEnd, Never>] = []
    private let notificationBroadcast = Broadcast<RemoteNotification>(replaysLatest: false)

    private(set) var isInitialized = false
    private(set) var protocolVersion = 0
    private(set) var capabilities: [String] = []
    private(set) var hostInfo: RemotePeerInfo?

    init(id: String, peer: RemotePublicKey, options: RemoteSessionOptions = RemoteSessionOptions()) {
        self.id = id
        self.peer = peer
        self.options = options
    }

    var isConnected: Bool { link != nil }

    /// Whether the session runs on a direct transport now, not on the relay.
    var isDirect: Bool { link?.isDirect ?? false }

    var unacknowledgedCount: Int { unacked.count }

    func supports(_ capability: String) -> Bool { capabilities.contains(capability) }

    /// Notifications from the host, in arrival order, from the moment of subscribing. Ends when the session closes.
    nonisolated func notifications() -> AsyncStream<RemoteNotification> {
        notificationBroadcast.subscribe()
    }

    // MARK: JSON-RPC

    /// Sends a request and waits for its response. While the session has no transport the request waits in the
    /// session and goes out after the next resume. Cancelling the task sends `$/cancelRequest`; after
    /// `requestTimeout` without an answer the request fails with `RemoteRequestTimeoutError` and the same
    /// cancellation goes out.
    func request(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try await request(method, params: params, timeout: options.requestTimeout)
    }

    /// Sends a request with an explicit deadline. `timeout` nil waits without a deadline, as the handshake does
    /// (its own timeout covers it).
    func request(_ method: String, params: JSONValue? = nil, timeout: Duration?) async throws -> JSONValue {
        guard !isClosed else { throw RemoteSessionClosedError(reason: closeReason) }
        nextRequestId += 1
        let id = nextRequestId
        var members: [String: JSONValue] = ["jsonrpc": "2.0", "id": .integer(id), "method": .string(method)]
        if let params { members["params"] = params }
        let body = try Self.checkSize(.object(members))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                if let timeout {
                    let deadlineSleep = options.deadlineSleep
                    requestTimeouts[id] = Task {
                        do { try await deadlineSleep(timeout) } catch { return }
                        await self.expireRequest(id, method: method)
                    }
                }
                send(body)
            }
        } onCancel: {
            Task { await self.cancelRequest(id) }
        }
    }

    func request<Params: Encodable & Sendable, Result: Decodable & Sendable>(
        _ method: String, params: Params, as type: Result.Type = Result.self
    ) async throws -> Result {
        let result = try await request(method, params: JSONValue.encode(params))
        do {
            return try JSONValue.decode(type, from: result)
        } catch {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "\(method) returned an unexpected result.")
        }
    }

    private func request<Params: Encodable & Sendable, Result: Decodable & Sendable>(
        _ method: String, params: Params, timeout: Duration?, as type: Result.Type
    ) async throws -> Result {
        let result = try await request(method, params: JSONValue.encode(params), timeout: timeout)
        do {
            return try JSONValue.decode(type, from: result)
        } catch {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "\(method) returned an unexpected result.")
        }
    }

    func notify(_ method: String, params: JSONValue? = nil) throws {
        guard !isClosed else { return }
        var members: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { members["params"] = params }
        send(try Self.checkSize(.object(members)))
    }

    /// Ends the session on both sides. Requests in flight fail.
    func close(reason: String? = nil) async {
        await closeCore(reason: reason, notifyPeer: true)
    }

    /// Waits until the current link ends, or returns at once when there is none.
    func waitForEnd() async -> RemoteSessionEnd {
        if isClosed { return .closed(reason: closeReason) }
        guard link != nil else { return .disconnected }
        return await withCheckedContinuation { endWaiters.append($0) }
    }

    // MARK: Client handshake support

    func initializeClient(_ params: RemoteInitializeParams) async throws {
        // The handshake's own timeout covers this request.
        let result: RemoteInitializeResult = try await request(
            RemoteProtocolConstants.initializeMethod, params: params, timeout: nil, as: RemoteInitializeResult.self)
        guard (params.minProtocolVersion...params.protocolVersion).contains(result.protocolVersion) else {
            throw RemoteProtocolError("The host chose protocol version \(result.protocolVersion), which this client does not speak.")
        }
        protocolVersion = result.protocolVersion
        capabilities = result.capabilities.filter(params.capabilities.contains)
        hostInfo = result.host
        isInitialized = true
    }

    /// Moves the session onto a link. Messages the host has acknowledged (`peerReceived`) are dropped and the rest are
    /// sent again on the new link. Any earlier link is closed.
    func attach(_ newLink: RemoteLink, peerReceived: Int) async throws {
        if isClosed {
            await newLink.dispose()
            throw RemoteSessionClosedError(reason: closeReason)
        }
        if peerReceived > sent {
            // The peer claims messages that were never sent. Refuse the link and leave the session as it was.
            await newLink.dispose()
            throw RemoteProtocolError("The peer acknowledged messages that were never sent.")
        }
        let previous = link
        link = newLink
        dropAcknowledged(peerReceived)
        for var message in unacked {
            message.ack = received
            newLink.post(.message(message))
        }
        unackedReceived = 0
        Task { await self.pump(newLink) }
        if let previous {
            endLink(previous)
            await previous.dispose()
        }
    }

    /// Stops using the current link without ending the session, as a client does before it reconnects, so the
    /// position it sends in `open` cannot move while the host answers.
    func detach() async {
        guard let current = link else { return }
        link = nil
        endLink(current)
        await current.dispose()
    }

    func closeCore(reason: String?, notifyPeer: Bool) async {
        guard !isClosed else { return }
        isClosed = true
        closeReason = reason
        let current = link
        link = nil
        if notifyPeer { current?.post(.close(RemoteCloseMessage(reason: reason))) }
        let failed = pending
        pending = [:]
        let timeouts = requestTimeouts
        requestTimeouts = [:]
        for task in timeouts.values { task.cancel() }
        for task in incoming.values { task.cancel() }
        incoming = [:]
        unacked = []
        let waiters = endWaiters
        endWaiters = []
        for waiter in waiters { waiter.resume(returning: .closed(reason: reason)) }
        notificationBroadcast.finish()
        let error = RemoteSessionClosedError(reason: reason)
        for continuation in failed.values { continuation.resume(throwing: error) }
        await current?.close(flushTimeout: .seconds(2))
    }

    // MARK: Internals

    private static func checkSize(_ body: JSONValue) throws -> JSONValue {
        // A body that cannot be encoded, such as one holding NaN, fails with the encoder's own error.
        let size = try RemoteWire.encode(body).count
        guard size <= RemoteProtocolConstants.maxMessageBytes else { throw RemoteMessageTooLargeError(size: size) }
        return body
    }

    private func send(_ body: JSONValue) {
        guard !isClosed else { return }
        sent += 1
        let message = RemoteDataMessage(seq: sent, ack: received, body: body)
        unacked.append(message)
        unackedReceived = 0
        link?.post(.message(message))
        // The host has been away so long that keeping everything for it would grow without bound. Ending the session
        // makes the client start a new one and fetch the state again.
        if unacked.count > options.maxUnackedMessages {
            Task { await self.closeCore(reason: "Too many unacknowledged messages.", notifyPeer: true) }
        }
    }

    private func cancelRequest(_ id: Int64) {
        requestTimeouts.removeValue(forKey: id)?.cancel()
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: CancellationError())
        try? notify(RemoteProtocolConstants.cancelRequestMethod, params: .object(["id": .integer(id)]))
    }

    private func expireRequest(_ id: Int64, method: String) {
        requestTimeouts.removeValue(forKey: id)
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: RemoteRequestTimeoutError(method: method))
        try? notify(RemoteProtocolConstants.cancelRequestMethod, params: .object(["id": .integer(id)]))
    }

    private func dropAcknowledged(_ ack: Int) {
        if let index = unacked.firstIndex(where: { $0.seq > ack }) {
            unacked.removeFirst(index)
        } else {
            unacked.removeAll()
        }
    }

    private func acknowledge(_ ack: Int) throws {
        guard ack <= sent else { throw RemoteProtocolError("The peer acknowledged messages that were never sent.") }
        dropAcknowledged(ack)
    }

    private func pump(_ link: RemoteLink) async {
        do {
            while let message = try await link.receive() {
                guard self.link === link else { return }
                switch message {
                case .message(let data):
                    try acknowledge(data.ack)
                    if data.seq <= received { continue }
                    guard data.seq == received + 1 else {
                        throw RemoteProtocolError("Expected message \(received + 1), got \(data.seq).")
                    }
                    received = data.seq
                    dispatch(data.body)
                    scheduleAck()
                case .ack(let ack):
                    try acknowledge(ack.ack)
                case .close(let close):
                    await closeCore(reason: close.reason ?? "Closed by the peer.", notifyPeer: false)
                    return
                default:
                    throw RemoteProtocolError("Unexpected \(message) on an open session.")
                }
            }
        } catch {
            // A broken frame ends this link only. The session resumes on the next one.
        }
        if self.link === link {
            self.link = nil
            endLink(link)
        }
        await link.dispose()
    }

    private func endLink(_ link: RemoteLink) {
        let waiters = endWaiters
        endWaiters = []
        for waiter in waiters { waiter.resume(returning: isClosed ? .closed(reason: closeReason) : .disconnected) }
    }

    private func scheduleAck() {
        unackedReceived += 1
        if unackedReceived >= options.ackEvery {
            link?.post(.ack(RemoteAckMessage(ack: received)))
            unackedReceived = 0
            return
        }
        guard !ackScheduled else { return }
        ackScheduled = true
        let delay = options.ackDelay
        Task {
            try? await Task.sleep(for: delay)
            self.flushAck()
        }
    }

    private func flushAck() {
        ackScheduled = false
        guard unackedReceived > 0, let link else { return }
        link.post(.ack(RemoteAckMessage(ack: received)))
        unackedReceived = 0
    }

    private func dispatch(_ body: JSONValue) {
        guard case .object(let members) = body, members["jsonrpc"] == .string("2.0") else {
            send(JSONRPC.error(id: nil, code: RemoteErrorCodes.invalidRequest, message: "Not a JSON-RPC 2.0 object."))
            return
        }
        let id = members["id"]
        if let methodValue = members["method"] {
            guard case .string(let method) = methodValue else {
                if let id { send(JSONRPC.error(id: id, code: RemoteErrorCodes.invalidRequest, message: "The method is not a string.")) }
                return
            }
            let params = members["params"]
            if let id {
                switch id {
                case .integer, .number, .string: handleRequest(id: id, method: method, params: params)
                default: send(JSONRPC.error(id: nil, code: RemoteErrorCodes.invalidRequest, message: "The id is not a number or a string."))
                }
            } else {
                handleNotification(method: method, params: params)
            }
            return
        }

        guard case .integer(let responseId) = id, let continuation = pending.removeValue(forKey: responseId) else { return }
        requestTimeouts.removeValue(forKey: responseId)?.cancel()
        if case .object(let error) = members["error"] {
            if case .integer(let code) = error["code"], case .string(let message) = error["message"] {
                continuation.resume(throwing: RemoteRPCError(code: Int(code), message: message, data: error["data"]))
            } else {
                continuation.resume(throwing: RemoteRPCError(code: RemoteErrorCodes.internalError, message: "The peer sent a malformed error."))
            }
        } else if let result = members["result"] {
            continuation.resume(returning: result)
        } else {
            continuation.resume(throwing: RemoteRPCError(
                code: RemoteErrorCodes.internalError, message: "The peer sent a response with neither result nor error."))
        }
    }

    private func handleNotification(method: String, params: JSONValue?) {
        if method == RemoteProtocolConstants.cancelRequestMethod {
            if case .object(let members) = params, let id = members["id"] { incoming[id]?.cancel() }
            return
        }
        let notification = RemoteNotification(method: method, params: params)
        options.notificationSink?(notification)
        notificationBroadcast.yield(notification)
    }

    private func handleRequest(id: JSONValue, method: String, params: JSONValue?) {
        guard let handler = options.requestHandler else {
            send(JSONRPC.error(id: id, code: RemoteErrorCodes.methodNotFound, message: "Unknown method: \(method)"))
            return
        }
        guard incoming[id] == nil else {
            send(JSONRPC.error(id: id, code: RemoteErrorCodes.invalidRequest, message: "A request with this id is still running."))
            return
        }
        incoming[id] = Task {
            var response: JSONValue
            do {
                response = JSONRPC.result(id: id, result: try await handler(method, params))
            } catch let error as RemoteRPCError {
                response = JSONRPC.error(id: id, code: error.code, message: error.message, data: error.data)
            } catch is CancellationError {
                response = JSONRPC.error(id: id, code: RemoteErrorCodes.requestCancelled, message: "The request was cancelled.")
            } catch {
                // Error text can name local details, so the peer gets only the code.
                response = JSONRPC.error(id: id, code: RemoteErrorCodes.internalError, message: "The request failed.")
            }
            self.finishIncoming(id: id, response: response)
        }
    }

    private func finishIncoming(id: JSONValue, response: JSONValue) {
        guard incoming.removeValue(forKey: id) != nil else { return }
        do {
            send(try Self.checkSize(response))
        } catch is RemoteMessageTooLargeError {
            send(JSONRPC.error(id: id, code: RemoteErrorCodes.internalError, message: "The response is too large."))
        } catch {
            send(JSONRPC.error(id: id, code: RemoteErrorCodes.internalError, message: "The request failed."))
        }
    }
}

/// Builds JSON-RPC 2.0 objects. A result is written even when it is null, which the specification requires.
enum JSONRPC {
    static func result(id: JSONValue, result: JSONValue?) -> JSONValue {
        .object(["jsonrpc": "2.0", "id": id, "result": result ?? .null])
    }

    static func error(id: JSONValue?, code: Int, message: String, data: JSONValue? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .integer(Int64(code)), "message": .string(message)]
        if let data { error["data"] = data }
        return .object(["jsonrpc": "2.0", "id": id ?? .null, "error": .object(error)])
    }
}

extension JSONValue: ExpressibleByStringLiteral {
    init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension JSONValue {
    /// Converts an `Encodable` value to a JSON value.
    static func encode(_ value: some Encodable) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: RemoteWire.encode(value))
    }

    /// Converts a JSON value to a `Decodable` type.
    static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        try JSONDecoder().decode(type, from: RemoteWire.encode(value))
    }
}
