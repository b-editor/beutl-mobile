import SwiftUI

@main
struct BeutlMobileApp: App {
    @State private var account: AccountSession
    @State private var hosts: HostDirectory
    @State private var demo = DemoMode()

    init() {
        ExportedVideos.shared.removeAll()
        if FakeData.scenario != nil {
            let (account, hosts) = FakeData.make()
            _account = State(initialValue: account)
            _hosts = State(initialValue: hosts)
        } else {
            let account = AccountSession()
            _account = State(initialValue: account)
            // Without a device key (the Keychain refused it) no desktop can be reached, so none is online.
            let status: any RemoteControlStatus = RemoteControlClient.make(account: account) ?? FakeRemoteControlStatus()
            _hosts = State(initialValue: HostDirectory(account: account, status: status))
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let session = demo.session {
                    RootView(account: session.account, hosts: session.hosts)
                } else {
                    RootView(account: account, hosts: hosts)
                }
            }
            .environment(demo)
        }
    }
}
