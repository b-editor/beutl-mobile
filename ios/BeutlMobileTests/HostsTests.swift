import Foundation
import Testing
@testable import BeutlMobile

struct DeviceListDecodingTests {
    @Test func decodesTheDevicesResponse() throws {
        let list = try RemoteDeviceList.decode(Data(#"""
        {"devices":[{"role":"host","key":"AAA","fingerprint":"fp1","name":"Studio Mac","platform":"macOS 26.2",
          "version":"1.3.0","createdAt":"2026-11-02T09:12:44.120Z","lastSeenAt":"2026-12-11T03:58:10.004Z"},
          {"role":"client","key":"BBB","fingerprint":"fp2","name":"iPhone","platform":"iOS","version":"1.0.0",
          "createdAt":"2026-12-10T22:01:00Z","lastSeenAt":"2026-12-11T03:59:00Z"}]}
        """#.utf8))
        #expect(list.devices.count == 2)
        let host = list.devices[0]
        #expect(host.role == .host)
        #expect(host.name == "Studio Mac")
        #expect(host.platform == "macOS 26.2")
        #expect(host.version == "1.3.0")
        #expect(host.lastSeenAt == Date(timeIntervalSince1970: 1_796_961_490.004))
        #expect(list.devices[1].createdAt == Date(timeIntervalSince1970: 1_796_940_060))
    }

    @Test func skipsDevicesItCannotRead() throws {
        let list = try RemoteDeviceList.decode(Data(#"""
        {"devices":[{"role":"watch","key":"A","fingerprint":"f","name":"n","platform":"p","version":"v",
          "createdAt":"2026-12-11T00:00:00.000Z","lastSeenAt":"2026-12-11T00:00:00.000Z"}]}
        """#.utf8))
        #expect(list.devices.isEmpty)
    }

    @Test func decodesTheFakeData() throws {
        #expect(try RemoteDeviceList.decode(Data(FakeData.devicesJSON.utf8)).devices.count == 4)
    }
}

struct HostSelectionTests {
    private func device(_ fingerprint: String, role: RemoteDevice.Role = .host, seen: TimeInterval) -> RemoteDevice {
        RemoteDevice(
            role: role, key: "k", fingerprint: fingerprint, name: fingerprint, platform: "macOS", version: "1",
            createdAt: .distantPast, lastSeenAt: Date(timeIntervalSince1970: seen))
    }

    private func peer(_ fingerprint: String, role: RemoteDevice.Role = .host) -> RelayPeer {
        RelayPeer(role: role, key: "k", fingerprint: fingerprint, name: "new \(fingerprint)", platform: "Windows", version: "2")
    }

    @Test func listsHostsOnlineFirstThenByLastSeen() {
        let entries = HostSelection.entries(
            devices: [device("a", seen: 300), device("phone", role: .client, seen: 400), device("b", seen: 200), device("c", seen: 100)],
            onlinePeers: [peer("c"), peer("phone", role: .client)],
            now: .now)
        #expect(entries.map(\.id) == ["c", "a", "b"])
        #expect(entries.map(\.isOnline) == [true, false, false])
    }

    @Test func addsAnOnlineHostTheListDoesNotHaveYet() {
        let now = Date(timeIntervalSince1970: 1_000)
        let entries = HostSelection.entries(devices: [device("a", seen: 300)], onlinePeers: [peer("new")], now: now)
        #expect(entries.map(\.id) == ["new", "a"])
        #expect(entries[0].device.name == "new new")
        #expect(entries[0].device.lastSeenAt == now)
    }

    @Test func keepsTheRememberedHost() {
        let entries = HostSelection.entries(devices: [device("a", seen: 300), device("b", seen: 200)], onlinePeers: [peer("a")], now: .now)
        #expect(HostSelection.resolve(remembered: "b", in: entries) == "b")
    }

    @Test func fallsBackToAnOnlineHostThenTheLastSeen() {
        let online = HostSelection.entries(devices: [device("a", seen: 300), device("b", seen: 200)], onlinePeers: [peer("b")], now: .now)
        #expect(HostSelection.resolve(remembered: "gone", in: online) == "b")
        let offline = HostSelection.entries(devices: [device("a", seen: 100), device("b", seen: 200)], onlinePeers: [], now: .now)
        #expect(HostSelection.resolve(remembered: nil, in: offline) == "b")
        #expect(HostSelection.resolve(remembered: "a", in: []) == nil)
    }

    @Test func remembersTheChoiceAcrossLaunches() {
        let defaults = UserDefaults(suiteName: "HostSelectionTests.\(UUID().uuidString)")!
        HostSelectionStore(defaults: defaults).remembered = "b"
        #expect(HostSelectionStore(defaults: defaults).remembered == "b")
        HostSelectionStore(defaults: defaults).remembered = nil
        #expect(HostSelectionStore(defaults: defaults).remembered == nil)
    }

    @Test func shortensTheFingerprintAsTheDesktopShowsIt() {
        #expect(HostText.shortFingerprint("hX2kQ9vLm4Rt7YpWc3Nb8JzS") == "hX2k Q9vL m4Rt 7YpW")
    }

    @MainActor
    @Test func directorySelectsAndConnectsToTheChosenHost() async throws {
        let store = InMemorySecureStore()
        try ProofKey.create(useSecureEnclave: false).save(to: store)
        try TokenStore(store: store).save(Credentials(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture))
        let account = AccountSession(
            server: BeutlServer(origin: URL(string: "https://beutl.example")!),
            transport: StubTransport { _ in (200, FakeData.devicesJSON) }, store: store)
        let status = FakeRemoteControlStatus(onlinePeers: [peer(FakeData.laptop)])
        let selection = HostSelectionStore(defaults: UserDefaults(suiteName: "HostDirectoryTests.\(UUID().uuidString)")!)
        let directory = HostDirectory(account: account, status: status, selection: selection)

        await directory.refresh()
        #expect(directory.hosts.count == 3)
        #expect(directory.selectedHost?.id == FakeData.laptop)
        #expect(status.connectedHost == FakeData.laptop)

        let office = try #require(directory.hosts.first { $0.id == FakeData.office })
        directory.select(office)
        #expect(directory.selectedHost?.id == FakeData.office)
        #expect(status.connectedHost == FakeData.office)
        #expect(selection.remembered == FakeData.office)
    }
}
