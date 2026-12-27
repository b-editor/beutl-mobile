import Observation

/// The demo: the app's own screens over a made-up desktop, to try the app without an account or a desktop. App Review
/// gets past the sign-in screen with it, as nobody is there to approve its phone on a desktop.
@MainActor
@Observable
final class DemoMode {
    /// What the screens run on during the demo. The account and the desktops are its own, so the user's tokens, device
    /// key and chosen desktop stay as they are.
    struct Session {
        let account: AccountSession
        let hosts: HostDirectory
    }

    private(set) var session: Session?

    var isActive: Bool { session != nil }

    /// Starts afresh each time: what was done in an earlier demo is gone.
    func start() {
        guard session == nil else { return }
        let (account, hosts) = FakeData.make(status: DemoDesktop.makeStatus())
        session = Session(account: account, hosts: hosts)
    }

    func end() {
        session = nil
    }
}
