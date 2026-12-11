import Foundation
import Observation

/// A device that is online on the account's relay right now, from its `peers` message.
struct RelayPeer: Hashable, Sendable {
    var role: RemoteDevice.Role
    var key: String
    var fingerprint: String
    var name: String
    var platform: String
    var version: String
}

/// Where this phone stands with one desktop.
enum HostControlState: Hashable, Sendable {
    /// Not connected and not trying, such as for a desktop the user has not picked.
    case idle
    case connecting
    case connected
    /// The desktop has not approved this phone yet and is asking its user.
    case approvalPending
    /// "Control from a phone" is off on the desktop.
    case controlOff
    /// The desktop refuses this phone's key.
    case untrusted
}

/// What the account and host screens need from the remote control client (b-editor/beutl-mobile#3).
///
/// ``RemoteControlClient`` implements it with its relay connection; ``FakeRemoteControlStatus`` stands in for
/// screenshots and previews. Implementations are `@Observable` so views follow changes.
@MainActor
protocol RemoteControlStatus: AnyObject {
    /// The other devices online on the relay, from its latest `peers` message.
    var onlinePeers: [RelayPeer] { get }
    /// The fingerprint of this phone's long-term key, which the desktop shows when it asks to approve
    /// the phone. `nil` until the key exists.
    var deviceFingerprint: String? { get }
    func controlState(forHost fingerprint: String) -> HostControlState
    /// The desktop the user picked, or `nil` for none. The client connects to it and drops any other.
    func connect(toHost fingerprint: String?)
    /// Runs the relay connection while true: while the app is in the foreground and signed in.
    func setActive(_ isActive: Bool)
    /// The project list of a desktop, over its connection. Ask for the desktop picked with ``connect(toHost:)``.
    func projectSource(forHost fingerprint: String?) -> any ProjectListSource
    /// The agent threads of a desktop's projects, over the same connection as its project list.
    func agentSource(forHost fingerprint: String?) -> any AgentSource
    /// The preview stream of a desktop's projects, signaled over the same connection.
    func previewSource(forHost fingerprint: String?) -> any PreviewSource
}

/// A ``RemoteControlStatus`` driven by hand.
@MainActor
@Observable
final class FakeRemoteControlStatus: RemoteControlStatus {
    var onlinePeers: [RelayPeer]
    var deviceFingerprint: String?
    var states: [String: HostControlState]
    private(set) var connectedHost: String?
    private(set) var isActive = false
    @ObservationIgnored let projects: any ProjectListSource
    @ObservationIgnored let agent: any AgentSource
    @ObservationIgnored let preview: any PreviewSource

    init(
        onlinePeers: [RelayPeer] = [], deviceFingerprint: String? = nil, states: [String: HostControlState] = [:],
        projects: any ProjectListSource = EmptyProjectListSource(), agent: any AgentSource = EmptyAgentSource(),
        preview: any PreviewSource = EmptyPreviewSource()
    ) {
        self.onlinePeers = onlinePeers
        self.deviceFingerprint = deviceFingerprint
        self.states = states
        self.projects = projects
        self.agent = agent
        self.preview = preview
    }

    func controlState(forHost fingerprint: String) -> HostControlState {
        if let state = states[fingerprint] { return state }
        let online = onlinePeers.contains { $0.fingerprint == fingerprint }
        return fingerprint == connectedHost && online ? .connected : .idle
    }

    func connect(toHost fingerprint: String?) {
        connectedHost = fingerprint
    }

    func setActive(_ isActive: Bool) {
        self.isActive = isActive
    }

    /// The same made-up projects for every desktop.
    func projectSource(forHost fingerprint: String?) -> any ProjectListSource {
        projects
    }

    /// The same made-up threads for every desktop.
    func agentSource(forHost fingerprint: String?) -> any AgentSource {
        agent
    }

    /// The same made-up scenes for every desktop.
    func previewSource(forHost fingerprint: String?) -> any PreviewSource {
        preview
    }
}
