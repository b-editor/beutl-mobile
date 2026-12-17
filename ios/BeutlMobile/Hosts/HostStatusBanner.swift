import SwiftUI

/// Says why the chosen desktop's projects cannot be shown: it is offline, waits to approve this
/// phone, or has control from a phone turned off. Hidden while connected.
struct HostStatusBanner: View {
    @Environment(HostDirectory.self) private var directory

    var body: some View {
        if let content {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: content.symbol)
                    .font(.title3)
                    .foregroundStyle(content.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 6) {
                    Text(content.title)
                        .font(.subheadline.weight(.semibold))
                    Text(content.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let fingerprint = content.fingerprint {
                        Text(HostText.shortFingerprint(fingerprint))
                            .font(.system(.body, design: .monospaced).weight(.medium))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(BeutlTheme.background, in: .rect(cornerRadius: 8))
                            .accessibilityLabel("This device's key fingerprint")
                            .accessibilityValue(fingerprint)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(BeutlTheme.surface, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(BeutlTheme.border))
            .padding(.horizontal)
            .padding(.top, 8)
            .frame(maxWidth: 640)
        }
    }

    private struct Content {
        var symbol: String
        var tint: Color
        var title: String
        var message: String
        var fingerprint: String? = nil
    }

    private var content: Content? {
        guard let host = directory.selectedHost else {
            guard directory.hasLoaded else { return nil }
            return Content(
                symbol: "desktopcomputer", tint: .secondary,
                title: String(localized: "No desktops yet"),
                message: String(localized: "Turn on Control from a phone in Beutl's Account settings on your desktop, signed in with this account."))
        }
        let name = host.device.name
        switch directory.controlState(of: host) {
        case .approvalPending:
            return Content(
                symbol: "lock.shield", tint: BeutlTheme.accent,
                title: String(localized: "Waiting for approval on \(name)"),
                message: String(localized: "Allow this device in the notification on the desktop. Check that it shows the same fingerprint:"),
                fingerprint: directory.status.deviceFingerprint)
        case .controlOff:
            return Content(
                symbol: "hand.raised", tint: BeutlTheme.warning,
                title: String(localized: "Control from a phone is off on \(name)"),
                message: String(localized: "Turn it on in Beutl's Account settings on the desktop."))
        case .untrusted:
            return Content(
                symbol: "xmark.shield", tint: BeutlTheme.warning,
                title: String(localized: "\(name) does not trust this device"),
                message: String(localized: "The desktop denied this device. Restart Beutl on the desktop to be asked again."),
                fingerprint: directory.status.deviceFingerprint)
        case .idle, .connecting:
            guard !host.isOnline else { return nil }
            return Content(
                symbol: "moon.zzz", tint: .secondary,
                title: String(localized: "\(name) is offline"),
                message: String(localized: "Showing saved projects and threads. Open Beutl on the desktop to control it from here. \(HostText.summary(host))."))
        case .connected:
            return nil
        }
    }
}
