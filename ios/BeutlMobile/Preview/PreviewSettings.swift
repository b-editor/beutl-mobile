import Foundation
import Network
import Observation

/// How much data the preview may use, chosen in its resolution menu.
enum PreviewDataUse: String, CaseIterable, Sendable {
    /// Saves data on a mobile network, and only there.
    case automatic
    case full
    case saving

    /// The quality to ask the desktop for.
    ///
    /// Saving data takes `reduced`: less than a third of the data, with sound. It stays while the scene is paused,
    /// since dragging the playhead takes as much data as playing. While only an agent changes the picture,
    /// `background` is enough: 4 small pictures a second, without sound.
    ///
    /// - Parameters:
    ///   - isMetered: The phone is on a mobile network, a Personal Hotspot, or a network in Low Data Mode.
    ///   - agentWorks: An agent works on the project, or waits for an approval in the middle of its work.
    ///   - hasReduced: The desktop has `reduced`. With an older one Automatic plays at `full`, and Always Save Data
    ///     at `background`.
    func quality(isMetered: Bool, agentWorks: Bool, isPlaying: Bool, hasReduced: Bool) -> RemotePreviewQuality {
        guard self == .saving || self == .automatic && isMetered else { return .full }
        if agentWorks && !isPlaying { return .background }
        if hasReduced { return .reduced }
        return self == .saving ? .background : .full
    }
}

/// What the preview remembers for every project and launch.
struct PreviewSettings: @unchecked Sendable {
    static let mutedKey = "PreviewIsMuted"
    static let dataUseKey = "PreviewDataUse"

    var defaults: UserDefaults = .standard

    var isMuted: Bool {
        get { defaults.bool(forKey: Self.mutedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.mutedKey) }
    }

    var dataUse: PreviewDataUse {
        get { defaults.string(forKey: Self.dataUseKey).flatMap(PreviewDataUse.init) ?? .automatic }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.dataUseKey) }
    }
}

/// Whether the phone's network is one to save data on.
@MainActor
@Observable
final class NetworkCost {
    /// A mobile network, a Personal Hotspot, or any network in Low Data Mode.
    private(set) var isMetered = false

    /// Follows the network until the task is cancelled.
    func follow() async {
        // Without a network there is no cost to tell: the last one stands until the next.
        for await path in NWPathMonitor() where path.status == .satisfied {
            let isMetered = path.isExpensive || path.isConstrained
            if isMetered != self.isMetered { self.isMetered = isMetered }
        }
    }
}
