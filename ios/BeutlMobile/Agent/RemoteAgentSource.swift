import Foundation

/// The `threads` methods and the project open and close (b-editor/beutl `docs/remote-control/README.md`).
enum RemoteThreadMethods {
    static let capability = "threads"
    static let list = "threads/list"
    static let history = "threads/history"
    static let subscribe = "threads/subscribe"
    static let unsubscribe = "threads/unsubscribe"
    static let event = "threads/event"
    static let toolOutput = "threads/toolOutput"
    static let openProject = "projects/open"
    static let closeProject = "projects/close"

    /// The capability of the methods that act on threads.
    static let writeCapability = "threads.write"
    static let providers = "agents/providers"
    static let create = "threads/create"
    static let send = "threads/send"
    static let respondPermission = "threads/respondPermission"
    static let answerQuestion = "threads/answerQuestion"
    static let cancelTurn = "threads/cancelTurn"

    /// The capability of Generative UI card responses, offered alongside `threads.write`.
    static let surfaceCapability = "threads.surface"
    static let respondSurface = "threads/respondSurface"
}

/// The desktop's Beutl does not show its agent threads to phones; it is older than this app.
struct RemoteThreadsUnsupportedError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Update Beutl on the desktop to see its agent threads here.")
    }
}

/// The desktop's Beutl shows its agent threads to phones but takes no actions from them; it is older than this app.
struct RemoteThreadActionsUnsupportedError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Update Beutl on the desktop to reply from the phone.")
    }
}

/// An ``AgentSource`` on one desktop's ``RemoteHostConnection``.
///
/// Requests wait until the connection is on a session. Events whose type this app does not know (from a newer
/// desktop) are skipped, not treated as a broken message.
actor RemoteAgentSource: AgentSource {
    nonisolated let connection: RemoteHostConnection
    private let retryDelay: Duration
    /// Subscriptions open per thread. The desktop holds one per thread and session, so only the last one to end
    /// unsubscribes: a thread screen that goes away must not end the one that replaced it.
    private var subscriberCounts: [String: Int] = [:]

    init(connection: RemoteHostConnection, retryDelay: Duration = .milliseconds(200)) {
        self.connection = connection
        self.retryDelay = retryDelay
    }

    func openProject(id: String) async throws -> RemoteProjectOpened {
        let params = try JSONValue.encode(RemoteProjectOpenParams(id: id))
        let result = try await call(RemoteThreadMethods.openProject, params: params, capability: RemoteProjectMethods.capability)
        return try decode(RemoteProjectOpened.self, from: result, method: RemoteThreadMethods.openProject)
    }

    func closeProject(id: String) async {
        guard let params = try? JSONValue.encode(RemoteProjectCloseParams(id: id)),
              let session = await connection.session, await !session.isClosed else { return }
        _ = try? await session.request(RemoteThreadMethods.closeProject, params: params)
    }

    func listThreads(projectId: String) async throws -> [RemoteThreadSummary] {
        let params = try JSONValue.encode(RemoteThreadListParams(projectId: projectId))
        let result = try await call(RemoteThreadMethods.list, params: params)
        return try decode(RemoteThreadList.self, from: result, method: RemoteThreadMethods.list).threads
    }

    func history(projectId: String, threadId: String, before: Int?, maxTurns: Int?) async throws
        -> RemoteThreadHistory
    {
        let params = try JSONValue.encode(
            RemoteThreadHistoryParams(projectId: projectId, threadId: threadId, before: before, maxTurns: maxTurns))
        let result = try await call(RemoteThreadMethods.history, params: params)
        guard let page = try? JSONValue.decode(LenientHistory.self, from: result) else {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "threads/history returned an unexpected result.")
        }
        return RemoteThreadHistory(events: page.events.entries, start: page.start, hasMore: page.hasMore)
    }

    func toolOutput(projectId: String, threadId: String, toolCallId: String) async throws -> RemoteToolOutput {
        let params = try JSONValue.encode(
            RemoteToolOutputParams(projectId: projectId, threadId: threadId, toolCallId: toolCallId))
        let result = try await call(RemoteThreadMethods.toolOutput, params: params)
        return try decode(RemoteToolOutput.self, from: result, method: RemoteThreadMethods.toolOutput)
    }

    func subscribe(projectId: String, threadId: String) async -> AsyncStream<AgentThreadUpdate> {
        // Both subscriptions start before the request, since the thread's first events can come before its answer.
        let events = AsyncQueue<Incoming>()
        let notifications = connection.notifications()
        let states = connection.states()
        let forwarders = [
            Task {
                for await notification in notifications where notification.method == RemoteThreadMethods.event {
                    guard let batch = try? JSONValue.decode(LenientEvents.self, from: notification.params ?? .null),
                          batch.threadId == threadId else { continue }
                    events.push(.events(RemoteThreadEvents(
                        threadId: batch.threadId, events: batch.events.entries, replace: batch.replace,
                        turnId: batch.turnId)))
                }
            },
            Task {
                // The first state is the one the connection is in now, not a change.
                var first = true
                for await state in states {
                    defer { first = false }
                    if !first, case .connected(let info) = state, info.needsResync { events.push(.resync) }
                }
            },
        ]
        let (stream, continuation) = AsyncStream.makeStream(of: AgentThreadUpdate.self)
        let params = RemoteThreadParams(projectId: projectId, threadId: threadId)
        subscriberCounts[threadId, default: 0] += 1
        let consumer = Task {
            if let update = await self.subscribeOnce(params) { continuation.yield(update) }
            while let event = await events.next() {
                switch event {
                case .events(let batch):
                    continuation.yield(.events(batch))
                case .resync:
                    continuation.yield(.resync)
                    if let update = await self.subscribeOnce(params) { continuation.yield(update) }
                }
            }
            continuation.finish()
        }
        let connection = connection
        continuation.onTermination = { _ in
            for task in forwarders { task.cancel() }
            consumer.cancel()
            events.finish()
            Task { await self.endSubscription(params, connection: connection) }
        }
        return stream
    }

    func threadListChanges(projectId: String) async -> AsyncStream<Void> {
        let notifications = connection.notifications()
        let states = connection.states()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let tasks = [
            Task {
                for await notification in notifications where notification.method == RemoteProjectMethods.changed {
                    guard let change = try? notification.decodeParams(as: RemoteProjectsChanged.self),
                          change.changed.contains(where: { $0.id == projectId }) else { continue }
                    continuation.yield()
                }
            },
            Task {
                var first = true
                for await state in states {
                    defer { first = false }
                    if !first, case .connected(let info) = state, info.needsResync { continuation.yield() }
                }
            },
        ]
        continuation.onTermination = { _ in
            for task in tasks { task.cancel() }
        }
        return stream
    }

    // MARK: Acting on threads

    func providers() async throws -> RemoteAgentProviders {
        let result = try await act(RemoteThreadMethods.providers, params: nil)
        return try decode(RemoteAgentProviders.self, from: result, method: RemoteThreadMethods.providers)
    }

    func createThread(projectId: String, providerId: String, model: String?, reasoningEffort: String?) async throws
        -> String
    {
        let params = try JSONValue.encode(RemoteThreadCreateParams(
            projectId: projectId, providerId: providerId, model: model, reasoningEffort: reasoningEffort))
        let result = try await act(RemoteThreadMethods.create, params: params)
        return try decode(RemoteThreadCreated.self, from: result, method: RemoteThreadMethods.create).threadId
    }

    func send(projectId: String, threadId: String, text: String) async throws -> RemoteThreadSent {
        let params = try JSONValue.encode(RemoteThreadSendParams(projectId: projectId, threadId: threadId, text: text))
        let result = try await act(RemoteThreadMethods.send, params: params)
        return try decode(RemoteThreadSent.self, from: result, method: RemoteThreadMethods.send)
    }

    func respondPermission(projectId: String, threadId: String, requestId: String,
                           decision: RemotePermissionDecision) async throws
    {
        let params = try JSONValue.encode(RemotePermissionResponseParams(
            projectId: projectId, threadId: threadId, requestId: requestId, decision: decision))
        _ = try await act(RemoteThreadMethods.respondPermission, params: params)
    }

    func answerQuestion(projectId: String, threadId: String, requestId: String, answers: [String: [String]])
        async throws
    {
        let params = try JSONValue.encode(RemoteQuestionAnswerParams(
            projectId: projectId, threadId: threadId, requestId: requestId,
            answers: answers.mapValues { .array($0.map(JSONValue.string)) }))
        _ = try await act(RemoteThreadMethods.answerQuestion, params: params)
    }

    func cancelTurn(projectId: String, threadId: String) async throws {
        let params = try JSONValue.encode(RemoteThreadParams(projectId: projectId, threadId: threadId))
        _ = try await act(RemoteThreadMethods.cancelTurn, params: params)
    }

    func respondSurface(projectId: String, threadId: String, answer: AgentSurfaceAnswer) async throws {
        let params = try JSONValue.encode(RemoteSurfaceResponseParams(
            projectId: projectId, threadId: threadId, toolCallId: answer.toolCallId,
            surfaceId: answer.surfaceId, surfaceTurnId: answer.surfaceTurnId, optionId: answer.optionId,
            formValues: answer.formValues, formSkipped: answer.formSkipped, prompt: answer.prompt,
            navigateUri: answer.navigateUri))
        _ = try await act(RemoteThreadMethods.respondSurface, params: params,
                          capability: RemoteThreadMethods.surfaceCapability)
    }

    /// Sends an action once the connection is on a session. Unlike a read, an action whose session ended before it
    /// was answered is not sent again: it may have run on the desktop, and a message must not run twice.
    private func act(_ method: String, params: JSONValue?,
                     capability: String = RemoteThreadMethods.writeCapability) async throws -> JSONValue {
        while true {
            try await waitUntilConnected()
            if let session = await connection.session, await !session.isClosed {
                guard await session.supports(capability) else {
                    throw RemoteThreadActionsUnsupportedError()
                }
                return try await session.request(method, params: params)
            }
            try await Task.sleep(for: retryDelay)
        }
    }

    private func endSubscription(_ params: RemoteThreadParams, connection: RemoteHostConnection) async {
        subscriberCounts[params.threadId, default: 1] -= 1
        guard subscriberCounts[params.threadId] == 0 else { return }
        subscriberCounts[params.threadId] = nil
        guard let body = try? JSONValue.encode(params),
              let session = await connection.session, await !session.isClosed else { return }
        _ = try? await session.request(RemoteThreadMethods.unsubscribe, params: body)
    }

    private enum Incoming: Sendable {
        case events(RemoteThreadEvents)
        case resync
    }

    private func subscribeOnce(_ params: RemoteThreadParams) async -> AgentThreadUpdate? {
        while !Task.isCancelled {
            do {
                let result = try await call(RemoteThreadMethods.subscribe, params: try JSONValue.encode(params))
                return .subscribed(try decode(RemoteThreadSubscribed.self, from: result, method: RemoteThreadMethods.subscribe))
            } catch is CancellationError {
                return nil
            } catch is RemoteRequestTimeoutError {
                // A transient timeout: subscribe again, so a slow desktop does not leave the thread without
                // live updates for the rest of the visit.
                do { try await Task.sleep(for: retryDelay) } catch { return nil }
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        return nil
    }

    /// Sends a request once the connection is on a session. A session that ends before it answers is tried again on
    /// the next one.
    private func call(_ method: String, params: JSONValue?, capability: String = RemoteThreadMethods.capability)
        async throws -> JSONValue
    {
        while true {
            try await waitUntilConnected()
            if let session = await connection.session, await !session.isClosed {
                guard await session.supports(capability) else {
                    throw capability == RemoteProjectMethods.capability
                        ? RemoteProjectsUnsupportedError() as any Error : RemoteThreadsUnsupportedError()
                }
                do {
                    return try await session.request(method, params: params)
                } catch is RemoteSessionClosedError {}
            }
            try await Task.sleep(for: retryDelay)
        }
    }

    private func waitUntilConnected() async throws {
        for await state in connection.states() {
            if case .connected = state { return }
            // A refused phone stays refused until the connection starts again, so the screen shows it.
            if case .rejected(let reason) = state { throw RemoteRejectedError(reason: reason) }
        }
        try Task.checkCancellation()
        throw RemoteNotConnectedError()
    }

    private func decode<T: Decodable>(_ type: T.Type, from value: JSONValue, method: String) throws -> T {
        do {
            return try JSONValue.decode(type, from: value)
        } catch {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "\(method) returned an unexpected result.")
        }
    }
}

/// Timeline entries read one at a time, skipping those this app cannot read (an event type a newer desktop added).
struct LenientTimelineEntries: Decodable, Sendable {
    let entries: [RemoteTimelineEntry]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var entries: [RemoteTimelineEntry] = []
        while !container.isAtEnd {
            if let entry = try? container.decode(RemoteTimelineEntry.self) {
                entries.append(entry)
            } else {
                _ = try container.decode(JSONValue.self)
            }
        }
        self.entries = entries
    }
}

/// `RemoteThreadEvents` with ``LenientTimelineEntries``.
private struct LenientEvents: Decodable {
    let threadId: String
    let events: LenientTimelineEntries
    let replace: Bool?
    let turnId: String?
}

/// `RemoteThreadHistory` with ``LenientTimelineEntries``.
private struct LenientHistory: Decodable {
    let events: LenientTimelineEntries
    let start: Int
    let hasMore: Bool
}
