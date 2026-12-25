import Foundation
import UniformTypeIdentifiers

/// The `threads` methods and the project open and close (b-editor/beutl `docs/remote-control/README.md`).
enum RemoteThreadMethods {
    static let capability = "threads"
    static let list = "threads/list"
    static let history = "threads/history"
    static let subscribe = "threads/subscribe"
    static let unsubscribe = "threads/unsubscribe"
    static let event = "threads/event"
    static let rewound = "threads/rewound"
    static let toolOutput = "threads/toolOutput"
    static let openProject = "projects/open"
    static let closeProject = "projects/close"

    /// The capability of ``rewound``: the desktop sends it only to phones that list this.
    static let rewindCapability = "threads.rewind"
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
    /// The capability of preview frame attachments on `threads/send`.
    static let frameCapability = "threads.frame"
    static let filesCapability = "threads.files"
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
    private let cache: RemoteCacheStore?
    private let fileTransfer: RemoteFileTransferClient?
    /// Subscriptions open per thread. The desktop holds one per thread and session, so only the last one to end
    /// unsubscribes: a thread screen that goes away must not end the one that replaced it.
    private var subscriberCounts: [String: Int] = [:]

    init(
        connection: RemoteHostConnection, retryDelay: Duration = .milliseconds(200),
        cache: RemoteCacheStore? = nil, fileTransfer: RemoteFileTransferClient? = nil
    ) {
        self.connection = connection
        self.retryDelay = retryDelay
        self.cache = cache
        self.fileTransfer = fileTransfer
    }

    func openProject(id: String) async throws -> RemoteProjectOpened {
        do {
            let params = try JSONValue.encode(RemoteProjectOpenParams(id: id))
            let result = try await read(
                RemoteThreadMethods.openProject, params: params, capability: RemoteProjectMethods.capability)
            let opened = try decode(RemoteProjectOpened.self, from: result, method: RemoteThreadMethods.openProject)
            await cache?.saveOpened(opened, host: connection.hostFingerprint, projectId: id)
            return opened
        } catch is RemoteHostOfflineError {
            guard let cached = await cache?.loadOpened(host: connection.hostFingerprint, projectId: id) else {
                throw RemoteHostOfflineError()
            }
            return cached
        }
    }

    func closeProject(id: String) async {
        if let params = try? JSONValue.encode(RemoteProjectCloseParams(id: id)),
           let session = await connection.session, await !session.isClosed {
            _ = try? await session.request(RemoteThreadMethods.closeProject, params: params)
        }
        await cache?.flush()
    }

    func listThreads(projectId: String) async throws -> [RemoteThreadSummary] {
        do {
            let params = try JSONValue.encode(RemoteThreadListParams(projectId: projectId))
            let result = try await read(RemoteThreadMethods.list, params: params)
            let threads = try decode(RemoteThreadList.self, from: result, method: RemoteThreadMethods.list).threads
            await cache?.updateThreads(threads, host: connection.hostFingerprint, projectId: projectId)
            return threads
        } catch is RemoteHostOfflineError {
            if let cached = await cache?.loadOpened(host: connection.hostFingerprint, projectId: projectId) {
                return cached.threads
            }
            throw RemoteHostOfflineError()
        }
    }

    func history(projectId: String, threadId: String, before: Int?, maxTurns: Int?) async throws
        -> RemoteThreadHistory
    {
        do {
            let params = try JSONValue.encode(
                RemoteThreadHistoryParams(projectId: projectId, threadId: threadId, before: before, maxTurns: maxTurns))
            let result = try await read(RemoteThreadMethods.history, params: params)
            guard let page = try? JSONValue.decode(LenientHistory.self, from: result) else {
                throw RemoteRPCError(
                    code: RemoteErrorCodes.internalError, message: "threads/history returned an unexpected result.")
            }
            let history = RemoteThreadHistory(events: page.events.entries, start: page.start, hasMore: page.hasMore)
            await cache?.saveHistory(
                history, before: before, host: connection.hostFingerprint, projectId: projectId, threadId: threadId)
            return history
        } catch is RemoteHostOfflineError {
            guard let cached = await cache?.loadHistory(
                before: before, host: connection.hostFingerprint, projectId: projectId, threadId: threadId)
            else { throw RemoteHostOfflineError() }
            return cached
        }
    }

    func toolOutput(projectId: String, threadId: String, toolCallId: String) async throws -> RemoteToolOutput {
        do {
            let params = try JSONValue.encode(
                RemoteToolOutputParams(projectId: projectId, threadId: threadId, toolCallId: toolCallId))
            let result = try await read(RemoteThreadMethods.toolOutput, params: params)
            let output = try decode(RemoteToolOutput.self, from: result, method: RemoteThreadMethods.toolOutput)
            await cache?.saveToolOutput(
                output, host: connection.hostFingerprint, projectId: projectId, threadId: threadId, toolCallId: toolCallId)
            return output
        } catch is RemoteHostOfflineError {
            guard let cached = await cache?.loadToolOutput(
                host: connection.hostFingerprint, projectId: projectId, threadId: threadId, toolCallId: toolCallId)
            else { throw RemoteHostOfflineError() }
            return cached
        }
    }

    func subscribe(projectId: String, threadId: String) async -> AsyncStream<AgentThreadUpdate> {
        // Both subscriptions start before the request, since the thread's first events can come before its answer.
        let events = AsyncQueue<Incoming>()
        let notifications = connection.notifications()
        let states = connection.states()
        let forwarders = [
            Task {
                for await notification in notifications {
                    switch notification.method {
                    case RemoteThreadMethods.event:
                        guard let batch = try? JSONValue.decode(LenientEvents.self, from: notification.params ?? .null),
                              batch.threadId == threadId else { continue }
                        let update = RemoteThreadEvents(
                            threadId: batch.threadId, events: batch.events.entries, replace: batch.replace,
                            turnId: batch.turnId)
                        await cache?.recordLive(
                            update, host: connection.hostFingerprint, projectId: projectId, threadId: threadId)
                        events.push(.events(update))
                    case RemoteThreadMethods.rewound:
                        guard let rewound = try? notification.decodeParams(as: RemoteThreadRewound.self),
                              rewound.threadId == threadId else { continue }
                        await cache?.rewind(
                            to: rewound.rewoundTurnId, host: connection.hostFingerprint, projectId: projectId,
                            threadId: threadId)
                        events.push(.rewound(rewound))
                    default:
                        continue
                    }
                }
            },
            Task {
                // The first state is the one the connection is in now, not a change.
                var first = true
                var wasOffline = false
                for await state in states {
                    defer { first = false }
                    switch state {
                    case .hostOffline, .waitingForRelay:
                        wasOffline = true
                    case .connected(let info):
                        if !first, info.needsResync || wasOffline { events.push(.resync) }
                        wasOffline = false
                    default:
                        break
                    }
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
                case .rewound(let rewound):
                    continuation.yield(.rewound(rewound))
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
                var wasOffline = false
                for await state in states {
                    defer { first = false }
                    switch state {
                    case .hostOffline, .waitingForRelay:
                        wasOffline = true
                    case .connected(let info):
                        if !first, info.needsResync || wasOffline { continuation.yield() }
                        wasOffline = false
                    default:
                        break
                    }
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

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?) async throws
        -> RemoteThreadSent
    {
        try await send(projectId: projectId, threadId: threadId, text: text, frame: frame, files: nil)
    }

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?,
              files: [RemoteThreadFileAttachment]?) async throws -> RemoteThreadSent
    {
        let params = try JSONValue.encode(RemoteThreadSendParams(
            projectId: projectId, threadId: threadId, text: text, frame: frame, files: files))
        let capability: String
        if let files, !files.isEmpty {
            capability = RemoteThreadMethods.filesCapability
        } else if frame != nil {
            capability = RemoteThreadMethods.frameCapability
        } else {
            capability = RemoteThreadMethods.writeCapability
        }
        let result = try await act(
            RemoteThreadMethods.send, params: params, capability: capability)
        return try decode(RemoteThreadSent.self, from: result, method: RemoteThreadMethods.send)
    }

    func importMaterial(projectId: String, fileURL: URL, name: String?) async throws -> RemoteMaterial {
        guard let fileTransfer else {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "File transfer is not available.")
        }
        while true {
            try await waitUntilConnectedOrOffline()
            if let session = await connection.session, await !session.isClosed {
                guard await session.supports(RemoteMaterialMethods.capability) else {
                    throw RemoteRPCError(code: RemoteErrorCodes.capabilityNotNegotiated,
                                         message: "Update Beutl on the desktop to import materials from the phone.")
                }
                break
            }
            try await Task.sleep(for: retryDelay)
        }
        let mediaType = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        let received = try await fileTransfer.upload(fileURL: fileURL, name: name, mediaType: mediaType)
        let params = try JSONValue.encode(RemoteImportMaterialParams(
            projectId: projectId, fileId: received.id, name: name))
        let result = try await act(
            RemoteMaterialMethods.importMaterial, params: params, capability: RemoteMaterialMethods.capability)
        return try decode(RemoteMaterial.self, from: result, method: RemoteMaterialMethods.importMaterial)
    }

    func startExport(projectId: String, scene: String?) async throws -> RemoteExport {
        let params = try JSONValue.encode(RemoteExportStartParams(projectId: projectId, scene: scene))
        let result = try await act(
            RemoteExportMethods.start, params: params, capability: RemoteExportMethods.capability)
        return try decode(RemoteExport.self, from: result, method: RemoteExportMethods.start)
    }

    func exportStatus(exportId: String) async throws -> RemoteExport {
        let params = try JSONValue.encode(RemoteExportParams(exportId: exportId))
        let result = try await act(
            RemoteExportMethods.status, params: params, capability: RemoteExportMethods.capability)
        return try decode(RemoteExport.self, from: result, method: RemoteExportMethods.status)
    }

    func cancelExport(exportId: String) async throws -> RemoteExport {
        let params = try JSONValue.encode(RemoteExportParams(exportId: exportId))
        let result = try await act(
            RemoteExportMethods.cancel, params: params, capability: RemoteExportMethods.capability)
        return try decode(RemoteExport.self, from: result, method: RemoteExportMethods.cancel)
    }

    func exportChanges() async -> AsyncStream<RemoteExport> {
        let notifications = connection.notifications()
        let (stream, continuation) = AsyncStream.makeStream(of: RemoteExport.self)
        let task = Task {
            for await notification in notifications where notification.method == RemoteExportMethods.changed {
                guard let export = try? notification.decodeParams(as: RemoteExport.self) else { continue }
                continuation.yield(export)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    func downloadExport(offerId: String, to destination: URL) async throws -> URL {
        guard let fileTransfer else {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "File transfer is not available.")
        }
        return try await fileTransfer.download(offerId: offerId, to: destination)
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
            try await waitUntilConnectedOrOffline()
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
        case rewound(RemoteThreadRewound)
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

    /// Reads wait only for an online session; when the desktop is offline they fail so the cache can answer.
    private func read(_ method: String, params: JSONValue?, capability: String = RemoteThreadMethods.capability)
        async throws -> JSONValue
    {
        while true {
            try await waitUntilConnectedOrOffline()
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

    private func waitUntilConnectedOrOffline() async throws {
        for await state in connection.states() {
            if case .connected = state { return }
            // A refused phone stays refused until the connection starts again, so the screen shows it.
            if case .rejected(let reason) = state { throw RemoteRejectedError(reason: reason) }
            switch state {
            case .hostOffline, .waitingForRelay, .stopped:
                throw RemoteHostOfflineError()
            default:
                break
            }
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
