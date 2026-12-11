import SwiftUI

/// Signs in first, then shows the projects of the chosen desktop.
struct RootView: View {
    let account: AccountSession
    let hosts: HostDirectory
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if account.state == .signedIn {
                let host = hosts.selectedHost?.id
                // A new list for each desktop: its state belongs to that desktop's connection. The account loads
                // outside it, in a container (a Group would hand its modifiers to the list), so a change of desktop
                // cannot cancel that.
                ZStack {
                    ProjectListView(
                        source: hosts.status.projectSource(forHost: host),
                        agent: hosts.status.agentSource(forHost: host),
                        preview: hosts.status.previewSource(forHost: host))
                        .id(host)
                }
                .task {
                    await account.loadProfile()
                    await hosts.refresh()
                }
                // The desktop shown can change without a pick, such as when the remembered one leaves the account
                // or the first desktop comes online.
                .onChange(of: host, initial: true) { _, host in hosts.status.connect(toHost: host) }
            } else {
                SignInView()
            }
        }
        .onChange(of: account.state) { _, state in
            if state == .signedOut { hosts.reset() }
        }
        // The relay runs only in the foreground and while signed in.
        .onChange(of: relayActive, initial: true) { _, active in hosts.status.setActive(active) }
        .environment(account)
        .environment(hosts)
        .background(BeutlTheme.background.ignoresSafeArea())
        .tint(BeutlTheme.accent)
        .preferredColorScheme(.dark)
    }

    private var relayActive: Bool {
        account.state == .signedIn && scenePhase != .background
    }
}
