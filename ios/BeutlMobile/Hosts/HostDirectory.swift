import Foundation
import Observation

/// The account's desktops and the one the user is controlling.
@MainActor
@Observable
final class HostDirectory {
    private(set) var devices: [RemoteDevice] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var loadFailed = false
    private(set) var rememberedFingerprint: String?

    let status: any RemoteControlStatus
    @ObservationIgnored private let account: AccountSession
    @ObservationIgnored private let selection: HostSelectionStore

    init(account: AccountSession, status: any RemoteControlStatus, selection: HostSelectionStore = HostSelectionStore()) {
        self.account = account
        self.status = status
        self.selection = selection
        rememberedFingerprint = selection.remembered
    }

    var hosts: [HostEntry] {
        HostSelection.entries(devices: devices, onlinePeers: status.onlinePeers, now: .now)
    }

    var selectedHost: HostEntry? {
        let hosts = hosts
        let id = HostSelection.resolve(remembered: rememberedFingerprint, in: hosts)
        return hosts.first { $0.id == id }
    }

    func controlState(of host: HostEntry) -> HostControlState {
        status.controlState(forHost: host.id)
    }

    func select(_ host: HostEntry) {
        selection.remembered = host.id
        rememberedFingerprint = host.id
        status.connect(toHost: host.id)
    }

    /// Fetches the account's devices. Offline desktops stay listed; who is online comes from the relay.
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let (data, response) = try await account.send(URLRequest(url: account.server.devicesEndpoint))
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            devices = try RemoteDeviceList.decode(data).devices
            loadFailed = false
        } catch {
            loadFailed = true
        }
        hasLoaded = true
        status.connect(toHost: selectedHost?.id)
    }

    /// Clears what belonged to the account that signed out.
    func reset() {
        devices = []
        hasLoaded = false
        loadFailed = false
        status.connect(toHost: nil)
    }
}
