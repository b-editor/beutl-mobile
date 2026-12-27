import SwiftUI

/// The current desktop at the top of the project list. One tap opens the account's desktops to switch or refresh them,
/// and what the user can do with the account: sign out, read the privacy policy or delete it on Beutl Web. In the demo
/// it leaves that instead.
struct HostPicker: View {
    @Environment(HostDirectory.self) private var directory
    @Environment(AccountSession.self) private var account
    @Environment(DemoMode.self) private var demo: DemoMode?

    var body: some View {
        Menu {
            Section("Desktops") {
                ForEach(directory.hosts) { host in
                    Button {
                        directory.select(host)
                    } label: {
                        // A menu shows the second text as the subtitle and the image beside them.
                        Text(host.device.name)
                        Text(HostText.summary(host))
                        if host.id == directory.selectedHost?.id {
                            Image(systemName: "checkmark")
                        } else {
                            Image(systemName: host.isOnline ? "desktopcomputer" : "moon.zzz")
                        }
                    }
                }
                if directory.hosts.isEmpty {
                    Text(directory.hasLoaded ? "No desktops yet" : "Loading…")
                }
            }
            Section {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await directory.refresh() }
                }
                Link(destination: account.server.privacyPolicyPage) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                if let demo, demo.isActive {
                    Button("Leave Demo", systemImage: "rectangle.portrait.and.arrow.right") { demo.end() }
                } else {
                    Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        account.signOut()
                    }
                    Link(destination: account.server.accountDeletionPage) {
                        Label("Delete Account on Beutl Web", systemImage: "person.crop.circle.badge.xmark")
                    }
                }
            } header: {
                if let profile = account.profile {
                    Text(profile.displayName ?? profile.name)
                }
            }
        } label: {
            HStack(spacing: 8) {
                if let host = directory.selectedHost {
                    StatusDot(isOnline: host.isOnline)
                    Text(host.device.name)
                        .lineLimit(1)
                } else {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(BeutlTheme.textSecondary)
                    Text("No desktop")
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(BeutlTheme.textPrimary)
            .padding(.horizontal, 4)
        }
        .accessibilityLabel("Desktop")
        .accessibilityValue(directory.selectedHost?.device.name ?? String(localized: "None"))
    }
}

enum HostText {
    /// "Online · macOS · 1.2.0", or "Last seen 3 hours ago · Windows · 1.2.0".
    static func summary(_ host: HostEntry, now: Date = .now) -> String {
        let presence = host.isOnline
            ? String(localized: "Online")
            : String(localized: "Last seen \(host.device.lastSeenAt.formatted(.relative(presentation: .named, unitsStyle: .wide)))")
        return [presence, host.device.platform, host.device.version].joined(separator: " · ")
    }

    /// The first 16 characters of a fingerprint, as the desktop shows them when it asks to approve a phone, in groups of four.
    static func shortFingerprint(_ fingerprint: String) -> String {
        let prefix = Array(fingerprint.prefix(16))
        return stride(from: 0, to: prefix.count, by: 4)
            .map { String(prefix[$0..<min($0 + 4, prefix.count)]) }
            .joined(separator: " ")
    }
}
