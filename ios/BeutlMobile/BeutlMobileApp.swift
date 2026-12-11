import SwiftUI

@main
struct BeutlMobileApp: App {
    @State private var account: AccountSession
    @State private var hosts: HostDirectory

    init() {
        if FakeData.scenario != nil {
            let (account, hosts) = FakeData.make()
            _account = State(initialValue: account)
            _hosts = State(initialValue: hosts)
        } else {
            let account = AccountSession()
            _account = State(initialValue: account)
            // Until the remote control client (#3) provides the relay's state, no desktop is online.
            _hosts = State(initialValue: HostDirectory(account: account, status: FakeRemoteControlStatus()))
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(account: account, hosts: hosts)
        }
    }
}
