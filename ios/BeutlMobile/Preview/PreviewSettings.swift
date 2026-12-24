import Foundation
import Network
import Observation

/// How much data the preview may use, chosen in its resolution menu.
enum PreviewDataUse: String, CaseIterable, Sendable {
    /// Full quality, but less on a mobile network while only the agent changes the picture.
    case automatic
    case full
    case saving

    /// The quality to ask the desktop for.
    ///
    /// The desktop codes a paused picture until it is sharp and then sends nothing until it changes, so a lower
    /// quality saves data only while an agent changes the picture. Playing keeps `full`: `background` has no sound
    /// and 4 frames a second.
    ///
    /// - Parameters:
    ///   - isMetered: The phone is on a mobile network, a Personal Hotspot, or a network in Low Data Mode.
    ///   - agentWorks: An agent works on the project, or waits for an approval in the middle of its work.
    func quality(isMetered: Bool, agentWorks: Bool, isPlaying: Bool) -> RemotePreviewQuality {
        switch self {
        case .full: .full
        case .saving: .background
        case .automatic: isMetered && agentWorks && !isPlaying ? .background : .full
        }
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
