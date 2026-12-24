import Foundation
import Testing
@testable import BeutlMobile

@Suite(.timeLimit(.minutes(1)))
struct RemoteSessionTests {
    let host = FakeHost()
    let identity = RemoteIdentity.generate()

    private func makeClient(
        capabilities: [String] = ["threads", "playback"], requestTimeout: Duration = .seconds(300),
        deadlines: DeadlineController? = nil
    ) async -> RemoteClient {
        var options = RemoteClientOptions(info: RemotePeerInfo(name: "Beutl for iOS", version: "1.0"), capabilities: capabilities)
        // No test here is about the timeouts, which are wall-clock time: long enough that a stalled runner cannot
        // reach them, so a stuck handshake or request fails on the suite's time limit instead.
        options.handshakeTimeout = .seconds(300)
        options.session.requestTimeout = requestTimeout
        if let deadlines { options.session.deadlineSleep = deadlines.sleep }
        options.session.ackDelay = .milliseconds(20)
        return RemoteClient(identity: identity, host: await host.publicKey, options: options)
    }

    private func connect(_ client: RemoteClient) async throws -> RemoteConnection {
        let (phone, desktop) = RemoteMemoryTransport.pair()
        let host = host
        Task { await host.serve(desktop) }
        return try await client.connect(over: phone)
    }

    @Test func startsAndInitializesANewSession() async throws {
        let client = await makeClient()
        let connection = try await connect(client)
        #expect(!connection.resumed)
        #expect(await host.opens == [RemoteOpenMessage()])
        let session = connection.session
        #expect(await session.isInitialized)
        #expect(await session.protocolVersion == 1)
        // The client keeps only what both sides support.
        #expect(await session.capabilities == ["threads"])
        #expect(await session.hostInfo == RemotePeerInfo(name: "Beutl", version: "2.0.0"))
    }

    @Test func requestsGetTheirResponsesAndNotificationsArrive() async throws {
        let client = await makeClient()
        let session = try await connect(client).session
        let notifications = session.notifications()

        async let result = session.request("echo", params: .object(["text": "hi"]))
        let request = try await next(host.received)
        #expect(request["method"] == "echo")
        #expect(request["params"] == .object(["text": "hi"]))
        await host.respond(to: request, result: "hi back")
        #expect(try await result == "hi back")

        await host.notifyClient("thread/updated", params: .object(["id": "t1"]))
        var iterator = notifications.makeAsyncIterator()
        #expect(await iterator.next() == RemoteNotification(method: "thread/updated", params: .object(["id": "t1"])))
    }

    @Test func rpcErrorsArriveAsErrors() async throws {
        let session = try await connect(await makeClient()).session
        let result = Task { try await session.request("missing") }
        let request = try await next(host.received)
        await host.respondError(to: request, code: RemoteErrorCodes.methodNotFound, message: "Unknown method: missing")
        await #expect(throws: RemoteRPCError(code: -32601, message: "Unknown method: missing")) { try await result.value }
    }

    @Test func resumeSendsAgainWhatTheOtherSideMissed() async throws {
        let client = await makeClient()
        let session = try await connect(client).session
        let notifications = session.notifications()

        await host.drop()
        #expect(await session.waitForEnd() == .disconnected)
        // Both sides send while the transport is down.
        async let result = session.request("projects/list")
        await host.notifyClient("thread/updated")
        try await eventually("the request to be queued") { await session.unacknowledgedCount == 1 }

        let connection = try await connect(client)
        #expect(connection.resumed)
        #expect(connection.session === session)
        #expect(await host.opens.last?.resume == RemoteResume(session: session.id, received: 1))

        let request = try await next(host.received)
        #expect(request["method"] == "projects/list")
        await host.respond(to: request, result: .array([]))
        #expect(try await result == .array([]))
        var iterator = notifications.makeAsyncIterator()
        #expect(await iterator.next()?.method == "thread/updated")
    }

    @Test func aNewSessionFailsWhatWasInFlight() async throws {
        let client = await makeClient()
        let old = try await connect(client).session
        let pending = Task { try await old.request("projects/list") }
        _ = try await next(host.received)

        await host.drop()
        await host.set(forgetsSessions: true)
        let connection = try await connect(client)
        #expect(!connection.resumed)
        #expect(connection.session !== old)
        #expect(await connection.session.isInitialized)
        await #expect(throws: RemoteSessionClosedError.self) { try await pending.value }
        #expect(await old.isClosed)
    }

    @Test func ignoresDuplicatesAndDropsTheLinkOnAGap() async throws {
        let session = try await connect(await makeClient()).session
        let notifications = session.notifications()
        var iterator = notifications.makeAsyncIterator()

        await host.notifyClient("first")
        #expect(await iterator.next()?.method == "first")
        let received = await session.received
        // The same number again is ignored.
        await host.post(.message(RemoteDataMessage(seq: received, ack: 1, body: .object(["jsonrpc": "2.0", "method": "again"]))))
        await host.notifyClient("second")
        #expect(await iterator.next()?.method == "second")

        // A gap ends the link; the session stays for a resume.
        await host.post(.message(RemoteDataMessage(seq: received + 5, ack: 1, body: .object(["jsonrpc": "2.0", "method": "gap"]))))
        #expect(await session.waitForEnd() == .disconnected)
        #expect(await !session.isClosed)
    }

    @Test func dropsTheLinkOnAFrameThatFailsToOpen() async throws {
        let session = try await connect(await makeClient()).session
        try await host.sendRaw(#"{"type":"sealed","counter":2,"data":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#)
        #expect(await session.waitForEnd() == .disconnected)
    }

    @Test func aChannelsLeftoverFramesDoNotStopTheHandshake() async throws {
        let client = await makeClient()
        let session = try await connect(client).session
        // A DataChannel used before still delivers what was on its way on the earlier link.
        let (phone, desktop) = RemoteMemoryTransport.pair(isDirect: true)
        try await desktop.send(#"{"type":"sealed","counter":9,"data":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#)
        let host = host
        Task { await host.serve(desktop) }
        let connection = try await client.connect(over: phone)
        #expect(connection.resumed)
        #expect(connection.session === session)
        #expect(await session.isDirect)
    }

    @Test func theHostClosingTheSessionFailsRequests() async throws {
        let session = try await connect(await makeClient()).session
        let pending = Task { try await session.request("projects/list") }
        _ = try await next(host.received)
        await host.closeSession(reason: "revoked")
        #expect(await session.waitForEnd() == .closed(reason: "revoked"))
        await #expect(throws: RemoteSessionClosedError(reason: "revoked")) { try await pending.value }
    }

    @Test func cancellingARequestSendsCancelRequest() async throws {
        let session = try await connect(await makeClient()).session
        let pending = Task { try await session.request("render") }
        let request = try await next(host.received)
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
        let cancel = try await next(host.received)
        #expect(cancel["method"] == "$/cancelRequest")
        #expect(cancel["params"] == .object(["id": request["id"]!]))
    }

    @Test func aRequestWithoutAnAnswerTimesOutAndIsCancelled() async throws {
        let deadlines = DeadlineController()
        let client = await makeClient(deadlines: deadlines)
        let session = try await connect(client).session
        let pending = Task { try await session.request("render") }
        let request = try await next(host.received)
        deadlines.fireNext()
        await #expect(throws: RemoteRequestTimeoutError(method: "render")) { try await pending.value }

        // The desktop is told to stop it, as when the caller cancels.
        let cancel = try await next(host.received)
        #expect(cancel["method"] == "$/cancelRequest")
        #expect(cancel["params"] == .object(["id": request["id"]!]))

        // A late answer is ignored and does not break the next request.
        await host.respond(to: request, result: "late")
        async let nextResult = session.request("echo")
        let nextRequest = try await next(host.received)
        await host.respond(to: nextRequest, result: "ok")
        #expect(try await nextResult == "ok")
    }

    @Test func aQueuedRequestCanResumeBeforeItsDeadline() async throws {
        let client = await makeClient()
        let session = try await connect(client).session
        await host.drop()
        #expect(await session.waitForEnd() == .disconnected)

        async let result = session.request("projects/list")
        try await eventually("the request to be queued") { await session.unacknowledgedCount == 1 }
        _ = try await connect(client)
        let request = try await next(host.received)
        await host.respond(to: request, result: .array(["p1"]))
        #expect(try await result == .array(["p1"]))
    }

    @Test func refusesMessagesOverTheLimit() async throws {
        let session = try await connect(await makeClient()).session
        let big = JSONValue.string(String(repeating: "x", count: RemoteProtocolConstants.maxMessageBytes))
        await #expect(throws: RemoteMessageTooLargeError.self) { try await session.request("big", params: big) }
        #expect(await session.unacknowledgedCount == 0)
    }

    @Test func reportsBodiesThatCannotBeEncodedAsEncodingErrors() async throws {
        let session = try await connect(await makeClient()).session
        await #expect(throws: EncodingError.self) { try await session.request("nan", params: .number(.nan)) }
        #expect(await session.unacknowledgedCount == 0)
    }

    @Test func acknowledgesAfterADelay() async throws {
        let session = try await connect(await makeClient()).session
        await host.notifyClient("event")
        // The client has nothing to send, so an ack goes out on its own.
        try await eventually("an ack") { await host.lastAck == 2 }
        #expect(await session.received == 2)
    }

    @Test func reportsRejections() async throws {
        await host.set(reject: .approvalRequired)
        let client = await makeClient()
        await #expect(throws: RemoteRejectedError(reason: .approvalRequired)) { try await connect(client) }
        await host.set(reject: .untrusted)
        await #expect(throws: RemoteRejectedError(reason: .untrusted)) { try await connect(client) }
        #expect(await client.session == nil)
    }
}
