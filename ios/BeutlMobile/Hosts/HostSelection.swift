import Foundation

/// A desktop of the account as the host picker shows it.
struct HostEntry: Hashable, Sendable, Identifiable {
    var device: RemoteDevice
    var isOnline: Bool

    var id: String { device.fingerprint }
}

enum HostSelection {
    /// The account's desktops for the picker: the published hosts, plus online hosts the list does
    /// not have yet (published after it was fetched). Online ones come first, then by last seen.
    static func entries(devices: [RemoteDevice], onlinePeers: [RelayPeer], now: Date) -> [HostEntry] {
        let online = Set(onlinePeers.filter { $0.role == .host }.map(\.fingerprint))
        var hosts = devices.filter { $0.role == .host }
        let known = Set(hosts.map(\.fingerprint))
        for peer in onlinePeers where peer.role == .host && !known.contains(peer.fingerprint) {
            hosts.append(RemoteDevice(
                role: .host, key: peer.key, fingerprint: peer.fingerprint, name: peer.name,
                platform: peer.platform, version: peer.version, createdAt: now, lastSeenAt: now))
        }
        return hosts
            .map { HostEntry(device: $0, isOnline: online.contains($0.fingerprint)) }
            .sorted { left, right in
                if left.isOnline != right.isOnline { return left.isOnline }
                return left.device.lastSeenAt > right.device.lastSeenAt
            }
    }

    /// The desktop to show: the one the user picked if the account still has it, otherwise the first
    /// online desktop, otherwise the one seen last.
    static func resolve(remembered: String?, in entries: [HostEntry]) -> String? {
        if let remembered, entries.contains(where: { $0.id == remembered }) { return remembered }
        return entries.first(where: \.isOnline)?.id ?? entries.first?.id
    }
}

/// Remembers the desktop the user picked. The fingerprint is public, so user defaults are enough.
struct HostSelectionStore: @unchecked Sendable {
    static let key = "SelectedHostFingerprint"

    var defaults: UserDefaults = .standard

    var remembered: String? {
        get { defaults.string(forKey: Self.key) }
        nonmutating set {
            if let newValue { defaults.set(newValue, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
        }
    }
}
