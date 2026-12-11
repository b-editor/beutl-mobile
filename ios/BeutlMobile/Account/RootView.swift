import SwiftUI

/// Signs in first, then shows the projects of the chosen desktop.
struct RootView: View {
    let account: AccountSession
    let hosts: HostDirectory

    var body: some View {
        Group {
            if account.state == .signedIn {
                // The fake source stands in until the remote control client provides one (#10).
                ProjectListView(source: FakeProjectListSource.sample())
                    .task {
                        await account.loadProfile()
                        await hosts.refresh()
                    }
            } else {
                SignInView()
            }
        }
        .onChange(of: account.state) { _, state in
            if state == .signedOut { hosts.reset() }
        }
        .environment(account)
        .environment(hosts)
        .background(BeutlTheme.background.ignoresSafeArea())
        .tint(BeutlTheme.accent)
        .preferredColorScheme(.dark)
    }
}
