import Foundation

/// A ``PreviewSource`` on one desktop's ``RemoteHostConnection``: the signaling travels on the phone's remote control
/// session, and the stream itself on a ``WebRTCPreviewPeer``. While the stream is connected, the session moves to its
/// control channel.
actor RemotePreviewSource: PreviewSource {
    typealias TurnIceServersProvider = @Sendable () async throws -> [RemoteIceServer]

    nonisolated let connection: RemoteHostConnection
    private let retryDelay: Duration
    private let turnServersProvider: TurnIceServersProvider?

    init(
        connection: RemoteHostConnection, retryDelay: Duration = .milliseconds(200),
        turnServers: TurnIceServersProvider? = nil
    ) {
        self.connection = connection
        self.retryDelay = retryDelay
        self.turnServersProvider = turnServers
    }

    func state(projectId: String, scene: String?) async throws -> RemotePlaybackState {
        try await playback(RemotePlaybackMethods.state, RemotePlaybackParams(projectId: projectId, scene: scene), retry: true)
    }

    func play(projectId: String) async throws -> RemotePlaybackState {
        try await playback(RemotePlaybackMethods.play, RemotePlaybackParams(projectId: projectId))
    }

    func pause(projectId: String) async throws -> RemotePlaybackState {
        try await playback(RemotePlaybackMethods.pause, RemotePlaybackParams(projectId: projectId))
    }

    func seek(projectId: String, time: Double) async throws -> RemotePlaybackState {
        try await playback(RemotePlaybackMethods.seek, RemotePlaybackSeekParams(projectId: projectId, time: time))
    }

    func step(projectId: String, frames: Int) async throws -> RemotePlaybackState {
        try await playback(RemotePlaybackMethods.step, RemotePlaybackStepParams(projectId: projectId, frames: frames))
    }

    func setResolution(projectId: String, resolution: RemotePlaybackResolution) async throws -> RemotePlaybackState {
        try await playback(
            RemotePlaybackMethods.setResolution,
            RemotePlaybackResolutionParams(projectId: projectId, resolution: resolution))
    }

    func offer(_ params: RemotePreviewOfferParams) async throws {
        _ = try await call(RemotePlaybackMethods.offer, params: try JSONValue.encode(params), retry: false)
    }

    func candidate(_ params: RemotePreviewCandidateParams) async throws {
        _ = try await call(RemotePlaybackMethods.candidate, params: try JSONValue.encode(params), retry: false)
    }

    func setQuality(projectId: String, mode: RemotePreviewQuality) async throws {
        let params = try JSONValue.encode(RemotePreviewQualityParams(projectId: projectId, mode: mode))
        _ = try await call(
            RemotePlaybackMethods.setQuality, params: params, retry: false,
            capability: mode == .reduced ? RemotePlaybackMethods.reducedCapability : RemotePlaybackMethods.capability)
    }

    func close(projectId: String) async {
        guard let params = try? JSONValue.encode(RemotePlaybackParams(projectId: projectId)),
              let session = await connection.session, await !session.isClosed else { return }
        _ = try? await session.request(RemotePlaybackMethods.close, params: params)
    }

    func subscribeTimeline(projectId: String, scene: String?) async throws -> RemoteTimelineOverview {
        let params = try JSONValue.encode(RemoteTimelineParams(projectId: projectId, scene: scene))
        let result = try await call(
            RemoteTimelineMethods.subscribe, params: params, retry: true, capability: RemoteTimelineMethods.capability)
        do {
            return try JSONValue.decode(RemoteTimelineOverview.self, from: result)
        } catch {
            throw RemoteRPCError(
                code: RemoteErrorCodes.internalError,
                message: "\(RemoteTimelineMethods.subscribe) returned an unexpected result.")
        }
    }

    func unsubscribeTimeline(projectId: String) async {
        guard let params = try? JSONValue.encode(RemoteTimelineParams(projectId: projectId)),
              let session = await connection.session, await !session.isClosed,
              await session.supports(RemoteTimelineMethods.capability) else { return }
        _ = try? await session.request(RemoteTimelineMethods.unsubscribe, params: params)
    }

    func events(projectId: String) async -> AsyncStream<PreviewEvent> {
        let notifications = connection.notifications()
        let states = connection.states()
        let (stream, continuation) = AsyncStream.makeStream(of: PreviewEvent.self)
        let tasks = [
            Task {
                for await notification in notifications {
                    switch notification.method {
                    case RemotePlaybackMethods.changed:
                        guard let state = try? notification.decodeParams(as: RemotePlaybackState.self),
                              state.projectId == projectId else { continue }
                        continuation.yield(.changed(state))
                    case RemotePlaybackMethods.signal:
                        guard let signal = try? notification.decodeParams(as: RemotePreviewSignal.self),
                              signal.projectId == projectId else { continue }
                        continuation.yield(.signal(signal))
                    case RemoteTimelineMethods.changed:
                        guard let overview = try? notification.decodeParams(as: RemoteTimelineOverview.self),
                              overview.projectId == projectId else { continue }
                        continuation.yield(.timeline(overview))
                    default:
                        continue
                    }
                }
            },
            Task {
                // The first state is the one the connection is in now, not a change.
                var first = true
                for await state in states {
                    defer { first = false }
                    if !first, case .connected(let info) = state, info.needsResync { continuation.yield(.resync) }
                }
            },
        ]
        continuation.onTermination = { _ in
            for task in tasks { task.cancel() }
        }
        return stream
    }

    func turnIceServers() async throws -> [RemoteIceServer] {
        guard let turnServersProvider else { return PreviewIceServers.standard }
        return try await turnServersProvider()
    }

    @MainActor func makePeer(projectId: String, iceServers: [RemoteIceServer], relayOnly: Bool) -> any PreviewPeer {
        let connection = connection
        return WebRTCPreviewPeer(iceServers: iceServers, relayOnly: relayOnly) { transport in
            Task { await connection.move(to: transport) }
        }
    }

    private func playback(_ method: String, _ params: some Encodable & Sendable, retry: Bool = false) async throws
        -> RemotePlaybackState
    {
        let result = try await call(method, params: try JSONValue.encode(params), retry: retry)
        do {
            return try JSONValue.decode(RemotePlaybackState.self, from: result)
        } catch {
            throw RemoteRPCError(code: RemoteErrorCodes.internalError, message: "\(method) returned an unexpected result.")
        }
    }

    /// Sends a request once the connection is on a session. With `retry`, a session that ends before it answers is
    /// tried again on the next one; without, the error is the caller's, since a step or a seek must not run twice.
    private func call(
        _ method: String, params: JSONValue?, retry: Bool, capability: String = RemotePlaybackMethods.capability
    ) async throws -> JSONValue {
        while true {
            try await waitUntilConnected()
            if let session = await connection.session, await !session.isClosed {
                guard await session.supports(capability) else { throw Self.unsupported(capability) }
                do {
                    return try await session.request(method, params: params)
                } catch let error as RemoteSessionClosedError {
                    if !retry { throw error }
                }
            }
            try await Task.sleep(for: retryDelay)
        }
    }

    /// What a desktop without the capability is too old for.
    private static func unsupported(_ capability: String) -> any Error {
        switch capability {
        case RemoteTimelineMethods.capability: RemoteTimelineUnsupportedError()
        case RemotePlaybackMethods.reducedCapability: RemoteReducedQualityUnsupportedError()
        default: RemotePlaybackUnsupportedError()
        }
    }

    private func waitUntilConnected() async throws {
        for await state in connection.states() {
            if case .connected = state { return }
            if case .rejected(let reason) = state { throw RemoteRejectedError(reason: reason) }
        }
        try Task.checkCancellation()
        throw RemoteNotConnectedError()
    }
}
