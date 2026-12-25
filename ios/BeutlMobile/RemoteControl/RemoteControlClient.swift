import Foundation
import Observation
import UIKit

/// The remote control client the screens use: this phone's relay socket, the desktop the user picked and that
/// desktop's project list. It implements ``RemoteControlStatus`` on ``RemoteRelayClient`` and
/// ``RemoteHostConnection``.
///
/// The relay runs only while ``setActive(_:)`` says so, which the app does while it is in the foreground and signed
/// in. One desktop is connected at a time; picking another stops the connection to the first.
@MainActor
@Observable
final class RemoteControlClient: RemoteControlStatus {
    private(set) var onlinePeers: [RelayPeer] = []
    let deviceFingerprint: String?
    /// The desktop the user picked, connected or not.
    private(set) var selectedHost: String?
    private var selectedState: HostControlState = .idle

    @ObservationIgnored let relay: RemoteRelayClient
    @ObservationIgnored private let identity: RemoteIdentity
    @ObservationIgnored private let options: RemoteClientOptions
    @ObservationIgnored private let approvalRetry: Duration
    @ObservationIgnored private let backoff: [Duration]
    @ObservationIgnored private let cache: RemoteCacheStore?
    @ObservationIgnored private let turnIceServers: @Sendable () async throws -> [RemoteIceServer]
    @ObservationIgnored private let fileHTTP: RemoteFileHTTP
    @ObservationIgnored private let fileOrigin: URL?
    @ObservationIgnored private var connection: RemoteHostConnection?
    @ObservationIgnored private var sources: [String: RemoteProjectListSource] = [:]
    @ObservationIgnored private var agentSources: [String: RemoteAgentSource] = [:]
    @ObservationIgnored private var previewSources: [String: RemotePreviewSource] = [:]
    @ObservationIgnored private var fileSources: [String: RemoteFileTransferClient] = [:]
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var peersTask: Task<Void, Never>?
    /// The last change of the relay's activity; the next one waits for it, so they apply in order.
    @ObservationIgnored private var activation: Task<Void, Never>?

    init(
        identity: RemoteIdentity, relay: RemoteRelayClient, options: RemoteClientOptions,
        approvalRetry: Duration = .seconds(5),
        backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)],
        cache: RemoteCacheStore? = nil,
        turnIceServers: @escaping @Sendable () async throws -> [RemoteIceServer] = { PreviewIceServers.standard },
        fileHTTP: @escaping RemoteFileHTTP = RemoteFileTransferClient.defaultHTTP,
        fileOrigin: URL? = nil
    ) {
        self.identity = identity
        self.relay = relay
        self.approvalRetry = approvalRetry
        self.backoff = backoff
        self.cache = cache
        self.turnIceServers = turnIceServers
        self.fileHTTP = fileHTTP
        self.fileOrigin = fileOrigin
        var options = options
        for capability in [
            RemoteProjectMethods.capability, RemoteThreadMethods.capability, RemoteThreadMethods.writeCapability,
            RemoteThreadMethods.surfaceCapability, RemoteThreadMethods.frameCapability, RemoteProjectCreateMethods.capability,
            RemoteMaterialMethods.capability, RemoteExportMethods.capability,
            RemoteThreadMethods.filesCapability, RemoteThreadMethods.rewindCapability,
            RemoteHostedRepositoryMethods.capability,
            RemoteFileMethods.capability,
            RemotePlaybackMethods.capability, RemotePlaybackMethods.reducedCapability, RemoteTimelineMethods.capability,
        ]
            where !options.capabilities.contains(capability)
        {
            options.capabilities.append(capability)
        }
        self.options = options
        deviceFingerprint = identity.publicKey.fingerprint
        let updates = relay.peerUpdates()
        peersTask = Task { [weak self] in
            for await peers in updates {
                self?.onlinePeers = peers.compactMap(Self.peer)
            }
        }
    }

    isolated deinit {
        peersTask?.cancel()
        stateTask?.cancel()
    }

    /// The client for the app: this phone's key from the Keychain and the account's DPoP-bound token on the relay
    /// request. Returns nil when the key cannot be read or made.
    static func make(account: AccountSession, identities: any RemoteIdentityStore = KeychainRemoteIdentityStore())
        -> RemoteControlClient?
    {
        guard let identity = try? identities.loadOrCreate() else { return nil }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let configuration = RemoteRelayConfiguration(
            baseURL: account.server.origin, deviceName: UIDevice.current.name, appVersion: version
        ) { [weak account] request in
            guard let account else { throw RemoteTransportClosedError() }
            return try await account.authorize(request)
        }
        let relay = RemoteRelayClient(key: identity.publicKey, configuration: configuration)
        let options = RemoteClientOptions(info: RemotePeerInfo(name: "Beutl for iOS", version: version))
        let serverOrigin = account.server.origin
        return RemoteControlClient(
            identity: identity, relay: relay, options: options, cache: .shared,
            turnIceServers: {
                [weak account] in
                guard let account else { throw RemoteTransportClosedError() }
                return try await account.previewIceServers()
            },
            fileHTTP: {
                [weak account] request in
                guard let account else { throw RemoteTransportClosedError() }
                guard let url = request.url,
                      RemoteFileTransferClient.isAllowedRelayURL(url, origin: serverOrigin) else {
                    throw RemoteRPCError(code: RemoteErrorCodes.invalidParams,
                                         message: "The desktop returned an unexpected Beutl Web file URL.")
                }
                return try await account.send(request)
            },
            fileOrigin: serverOrigin)
    }

    func setActive(_ isActive: Bool) {
        let previous = activation
        let relay = relay
        activation = Task {
            await previous?.value
            await relay.setActive(isActive)
        }
    }

    func controlState(forHost fingerprint: String) -> HostControlState {
        fingerprint == selectedHost ? selectedState : .idle
    }

    func connect(toHost fingerprint: String?) {
        if fingerprint == selectedHost {
            // A desktop that refused this phone or has control off is asked again when the user picks it or refreshes.
            if (selectedState == .untrusted || selectedState == .controlOff), let connection {
                Task { await connection.start() }
            }
            return
        }
        stateTask?.cancel()
        stateTask = nil
        if let previous = connection { Task { await previous.stop() } }
        connection = nil
        selectedHost = fingerprint
        selectedState = .idle
        sources = sources.filter { $0.key == fingerprint }
        agentSources = agentSources.filter { $0.key == fingerprint }
        previewSources = previewSources.filter { $0.key == fingerprint }
        fileSources = fileSources.filter { $0.key == fingerprint }
        guard let fingerprint else { return }
        let connection = hostConnection(for: fingerprint)
        self.connection = connection
        let states = connection.states()
        stateTask = Task { [weak self] in
            for await state in states {
                guard let self, self.selectedHost == fingerprint else { return }
                self.selectedState = Self.controlState(state)
            }
        }
        Task { await connection.start() }
    }

    func projectSource(forHost fingerprint: String?) -> any ProjectListSource {
        guard let fingerprint else { return EmptyProjectListSource() }
        if let source = sources[fingerprint] { return source }
        let source = RemoteProjectListSource(connection: hostConnection(for: fingerprint), cache: cache)
        sources[fingerprint] = source
        return source
    }

    func agentSource(forHost fingerprint: String?) -> any AgentSource {
        guard let fingerprint else { return EmptyAgentSource() }
        if let source = agentSources[fingerprint] { return source }
        let fileTransfer = fileTransfer(forHost: fingerprint)
        let source = RemoteAgentSource(
            connection: fileTransfer?.connection ?? hostConnection(for: fingerprint), cache: cache,
            fileTransfer: fileTransfer)
        agentSources[fingerprint] = source
        return source
    }

    func previewSource(forHost fingerprint: String?) -> any PreviewSource {
        guard let fingerprint else { return EmptyPreviewSource() }
        if let source = previewSources[fingerprint] { return source }
        let source = RemotePreviewSource(connection: hostConnection(for: fingerprint), turnServers: turnIceServers)
        previewSources[fingerprint] = source
        return source
    }

    /// The file transfer client and account-authorized HTTP client for a desktop.
    func fileTransfer(forHost fingerprint: String?) -> RemoteFileTransferClient? {
        guard let fingerprint else { return nil }
        if let source = fileSources[fingerprint] { return source }
        let source = RemoteFileTransferClient(
            connection: hostConnection(for: fingerprint), http: fileHTTP, allowedOrigin: fileOrigin)
        fileSources[fingerprint] = source
        return source
    }

    /// The connection to a desktop, which the project, agent and preview sources of that desktop share.
    private func hostConnection(for fingerprint: String) -> RemoteHostConnection {
        if let connection, connection.hostFingerprint == fingerprint { return connection }
        if let source = sources[fingerprint] { return source.connection }
        if let source = agentSources[fingerprint] { return source.connection }
        if let source = previewSources[fingerprint] { return source.connection }
        if let source = fileSources[fingerprint] { return source.connection }
        return RemoteHostConnection(
            relay: relay, identity: identity, hostFingerprint: fingerprint, options: options,
            approvalRetry: approvalRetry, backoff: backoff)
    }

    static func controlState(_ state: RemoteConnectionState) -> HostControlState {
        switch state {
        case .idle, .stopped, .waitingForRelay, .hostOffline: .idle
        case .connecting, .reconnecting: .connecting
        case .awaitingApproval: .approvalPending
        case .rejected(.controlOff): .controlOff
        case .rejected: .untrusted
        case .connected: .connected
        }
    }

    private static func peer(_ peer: RemoteRelayPeer) -> RelayPeer? {
        guard let role = RemoteDevice.Role(rawValue: peer.role) else { return nil }
        return RelayPeer(
            role: role, key: peer.key, fingerprint: peer.fingerprint, name: peer.name, platform: peer.platform,
            version: peer.version)
    }
}
