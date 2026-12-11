import SwiftUI

/// The first screen: the projects on the paired desktop.
///
/// A placeholder until the remote control session exists. Pairing and the real
/// project list come in later issues.
struct ProjectListView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("No Desktop Paired", systemImage: "desktopcomputer")
            } description: {
                Text("Sign in with your Beutl account and approve this device in Beutl on your desktop to see its projects here.")
            }
            .navigationTitle("Projects")
            // Host picker and the chosen desktop's state (#4).
            .toolbar { ToolbarItem(placement: .topBarLeading) { HostPicker() } }
            .safeAreaInset(edge: .top) { HostStatusBanner() }
        }
    }
}

#Preview {
    let (account, hosts) = FakeData.make()
    ProjectListView()
        .environment(account)
        .environment(hosts)
}
